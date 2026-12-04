// PLATFORM SURFACES ON EVERY DEVICE (RENDER-PLAN §4).
//
// render_robustness_test covers the pages the model generates. Nothing covered
// the platform's own screens — the home rail and the host desk — on a small
// phone or at a large font, and those are the screens every host opens every
// day. This draws each one across the same device matrix, in real fonts, and
// fails on any exception or layout overflow, naming the source line.
//
// Run: `flutter test test/platform_surfaces_render_test.dart`

import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/models/friend.dart';
import 'package:autogenesis_frontend/models/notification_item.dart';
import 'package:autogenesis_frontend/models/template.dart';
import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/event_context.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/alerts_compose_screen.dart';
import 'package:autogenesis_frontend/ui/home_needs.dart' show HomeRundownColumn;
import 'package:autogenesis_frontend/ui/build_wait_screen.dart';
import 'package:autogenesis_frontend/ui/create_app_dialog.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';
import 'package:autogenesis_frontend/ui/friends_screen.dart';
import 'package:autogenesis_frontend/ui/miniapp_screen.dart';
import 'package:autogenesis_frontend/ui/profile_screen.dart';
import 'package:autogenesis_frontend/ui/timeline_screen.dart';
import 'package:autogenesis_frontend/ui/you_screen.dart';
import 'package:autogenesis_frontend/widgets/centered_content.dart' show kFrameSplitBreakpoint;
import 'package:autogenesis_frontend/widgets/mimi_ui.dart' show MimiColumnTitle, MimiSwitch;
import 'package:autogenesis_frontend/widgets/house_palette.dart';
import 'package:autogenesis_frontend/theme/theme_provider.dart';
import 'package:autogenesis_frontend/ui/you_sheet.dart';
import 'package:autogenesis_frontend/widgets/cadence_picker.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:autogenesis_frontend/widgets/event_messages.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart' show EventPanelEmbed, EventPanelPage;
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:autogenesis_frontend/widgets/addition_landed_notice.dart';
import 'package:autogenesis_frontend/widgets/handle_all_sheet.dart';
import 'package:autogenesis_frontend/widgets/mimi_panel_theme.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/make_it_yours_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';
import 'support/transparent_images.dart';
import 'package:autogenesis_frontend/widgets/domain_door.dart';

class _Device {
  final String name;
  final Size size;
  final double textScale;
  const _Device(this.name, this.size, this.textScale);
}

const _devices = [
  _Device('small-phone', Size(320, 640), 1.0),
  _Device('phone-largest-text', Size(360, 740), 2.0),
  // iOS's largest accessibility size (RENDER-PLAN part 2).
  _Device('ios-a11y-largest', Size(390, 844), 3.1),
  _Device('tablet', Size(768, 1024), 1.0),
  _Device('web-wide', Size(1280, 900), 1.0),
];

/// Pump [child] on [d], run [act], and return every exception with the source
/// line that raised it (Flutter prints full detail for the first only).
Future<List<String>> _problems(
  WidgetTester tester,
  _Device d,
  Widget child, {
  Future<void> Function()? act,
  // The account's dark mode on (HOUSE-PALETTE-PLAN part 2): the child is
  // drawn inside the house's scope, as the home and every platform screen
  // draw theirs.
  bool houseDark = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = d.size;
  addTearDown(tester.view.reset);

  final origOnError = FlutterError.onError;
  final sources = <String>[];
  final summaries = <String>[];
  FlutterError.onError = (details) {
    final m = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(details.toString());
    sources.add(m?.group(0) ?? '');
    summaries.add('${details.exception}'.split('\n').first);
    origOnError?.call(details);
  };

  await tester.pumpWidget(ChangeNotifierProvider<ThemeProvider>.value(
    value: ThemeProvider(darkMode: houseDark),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      // Which routes were opened from inside an event (the event wall), as
      // the app's MaterialApp has.
      navigatorObservers: [HouseRouteLedger.instance],
      // The text size wraps the NAVIGATOR, the way a device's setting reaches
      // every route. It used to wrap `home` only, so every sheet, dialog and
      // panel opened from it drew at 1x on the "largest text" devices — found
      // by looking at the render, after a green run (RENDER-PLAN part 2).
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(d.textScale)),
        child: nav!,
      ),
      home: houseDark
          ? HouseScope(
              child: Scaffold(
                backgroundColor: HousePalette.darkLook.ground,
                body: SafeArea(child: child),
              ),
            )
          : Scaffold(body: SafeArea(child: child)),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  if (act != null) {
    await act();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  FlutterError.onError = origOnError;
  final out = <String>[];
  Object? ex;
  var n = 0;
  while ((ex = tester.takeException()) != null) {
    final at = n < sources.length && sources[n].isNotEmpty ? ' (at ${sources[n]})' : '';
    out.add('${'$ex'.split('\n').first}$at');
    n++;
  }
  // "Multiple exceptions (N)" is one takeException carrying N errors.
  if (n > 0 && sources.length > n) {
    for (var i = 1; i < sources.length; i++) {
      final at = sources[i].isNotEmpty ? ' (at ${sources[i]})' : '';
      out.add('also: ${summaries[i]}$at');
    }
  }
  return out;
}

// ── the rail ────────────────────────────────────────────────────────────────

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Every kind of row the rail draws, with titles long enough to find the edge.
List<Build> _railRows() {
  final today = DateTime.now();
  Build row(int id, String title, Map<String, dynamic> extra) => Build.fromJson({
        'id': id,
        'title': title,
        'role': 'owner',
        'status': 'ready',
        ...extra,
      });
  return [
    row(1, "Priya's surprise 40th birthday dinner at the rooftop place", {
      'lifecycle': 'dated',
      'lifecycle_next': _iso(today),
      'start_time': '19:30',
      'place': 'The Rooftop, 1200 Very Long Street Name Avenue',
      'rsvp_counts': {'going': 18, 'maybe': 3, 'no': 1},
    }),
    row(2, 'Saturday morning neighbourhood clean-up and coffee', {
      'lifecycle': 'dated',
      'lifecycle_next': _iso(today.add(const Duration(days: 3))),
    }),
    row(3, 'Thursday night band practice in the garage', {
      'lifecycle': 'recurring',
      'lifecycle_param': 'weekly:thu',
      'lifecycle_next': _iso(today.add(const Duration(days: 5))),
      'lifecycle_label': 'Weekly · Thu',
    }),
    // Two rows still carrying RETIRED shapes, which is what this render
    // surface has to survive: goal (UX-AUDIT-9) and ongoing (AFTER-PLAN).
    row(4, 'Roof repair fund for the community hall', {'lifecycle': 'goal'}),
    row(5, 'Dog meal planner for the whole household', {'lifecycle': 'ongoing'}),
    row(6, 'Book club – picking the next date together', {
      'lifecycle': 'tbd',
      'lifecycle_param': 'recurring',
      'scheduling': {'instrument': 'slot_grid', 'answered': 3, 'roster': 6},
    }),
    row(7, 'Friendsgiving potluck', {'lifecycle': 'dated'}),
    // MULTIDAY-PLAN: day two of a weekend away – under TODAY with its count
    // and its range, the longest when-line a dated row now carries.
    row(8, 'Lake weekend at the cabin with everyone from the old flat', {
      'lifecycle': 'dated',
      'lifecycle_next': _iso(today.subtract(const Duration(days: 1))),
      'last_day': _iso(today.add(const Duration(days: 30))),
      'span_day': [2, 32],
      'range_label': 'Fri, Sep 18 – Sun, Oct 18',
      'over': false,
      'start_time': '17:00',
      'place': 'The cabin, 48 Very Long Lakeside Road',
    }),
  ];
}

// ── the desk ────────────────────────────────────────────────────────────────

// ONE-PASS: a service whose only job is to hand the strip a pending list.
class _FakeDeskSvc extends BuildChannelService {
  _FakeDeskSvc() : super(socketClient: SocketClient.guest('surfaces'), buildId: 1);

  // The desk's Ideas read these two getters and nothing else — a fake any
  // laxer than the real getters would be verifying a world that does not
  // exist. Empty by default, as on most events.
  List<Map<String, dynamic>> pending = const [];
  List<Map<String, dynamic>> offered = const [];

  @override
  List<Map<String, dynamic>> get pendingAdds => List.unmodifiable(pending);

  @override
  List<Map<String, dynamic>> get additions => List.unmodifiable(offered);

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  // MESSAGES-PLAN: Messages → Guests, as the server answers `host_threads`.
  List<Map<String, dynamic>> guestThreads = const [];

  @override
  Future<List<Map<String, dynamic>>?> hostThreads() async => guestThreads;

  // The guest list, as the server answers `list_members`.
  Map<String, dynamic> directory = const {'members': [], 'can_manage': false};

  @override
  Future<Map<String, dynamic>> membersDirectory() async => directory;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  // ASSISTANT-BLUEPRINT §3.4: the saved answers – a suggested one drawn from
  // the details, a host's own, and a long one for the 3.1x pass.
  @override
  Future<List<Map<String, dynamic>>> answers({String? op, Map<String, dynamic>? answer, String? id, String source = 'jobs'}) async => const [
        {'id': 'live:where', 'q': 'Where is it?', 'text': "It's at the rooftop place on Wilson – the address is on the event once you've answered.", 'state': 'suggested', 'live': 'where', 'source': 'details'},
        {'id': 'a:1', 'q': 'Can I bring my partner?', 'text': 'Plus ones are welcome – add their name when you answer so we can set a place for them.', 'state': 'approved', 'source': 'desk'},
      ];

  @override
  Future<Map<String, dynamic>> hostActivity() async {
    final now = DateTime.now().toUtc();
    String ago(int h) => now.subtract(Duration(hours: h)).toIso8601String();
    return {
      'coming': {
        'rows': [
          {'detail': 'The day-before message goes out Friday at 10 AM to everyone who said yes or maybe'},
        ],
      },
      'entries': [
        {'at': ago(1), 'who': 'guests', 'text': 'Priya, Sam, Ana, Ben and Cleo are coming – 23 going now', 'row': 'news:rsvps', 'unread': true},
        {'at': ago(2), 'who': 'mimi', 'text': 'Let Sam off the waitlist into the open seat', 'row': 'watch:waitlist', 'undo': {'version_index': 3}},
        {'at': ago(30), 'who': 'alert', 'text': 'When 20 people are going: 20 people are going', 'row': 'alert:9'},
      ],
    };
  }

  @override
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    String? picture,
  }) async =>
      (
        plan: false,
        answer: "Six people haven't answered: **Ana, Ben, Cleo** and 3 more. RSVPs close Thursday.",
        actions: <Map<String, dynamic>>[
          {'kind': 'blast', 'audience': 'not_responded', 'message': 'Quick one – are you in for Saturday? Tap to answer by Thursday.'},
          {'kind': 'remind', 'prompt': 'Tell me if nobody claims the turkey by Friday morning'},
        ],
      );

  @override
  Future<Map<String, dynamic>> previewWatch(String sentence, {int? ruleId, String? said, String? replaces}) async => {
        'token': 't',
        'kind': 'still',
        'sentence': 'If Turkey is still unclaimed on Fri 18 Sep',
        'detail': '23 people are going now – Mimi tells you the next time it happens.',
        'can_act': false,
        'already': false,
      };

  // ── the event itself (RENDER-PLAN part 2): Messages and Settings read it ──
  //
  // These getters sit on private fields in the real service, and several
  // read `_build` directly, so overriding `build` alone would not reach them.

  Map<String, dynamic>? buildMap = _eventBuild();
  Map<String, dynamic> details = _eventDetails();
  List<Map<String, dynamic>> messages = _chat();

  @override
  Map<String, dynamic>? get build => buildMap;

  @override
  Map<String, dynamic>? get ast => <String, dynamic>{
        'screens': <String, dynamic>{
          'ui': <String, dynamic>{
            'type': 'Page',
            'children': <dynamic>[
              <String, dynamic>{'type': 'Rsvp', 'asks': <dynamic>[]},
            ],
          },
        },
      };

  @override
  Map<String, dynamic> get eventDetails => details;

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => 'https://example.com/e/1.ics';

  // TIME-SHAPE-PLAN §3: the When page's "Kind of event" rows, drawn from the
  // server's answer for a dated event people already know.
  @override
  Future<Map<String, dynamic>?> shapeOptions() async => {
        'shape': 'dated',
        'fresh': false,
        'over': false,
        'retro': false,
        'moves': {'dated': 'same', 'recurring': 'in_place', 'tbd': 'group'},
        'cadences': [
          {'cadence': 'weekly:sat', 'label': 'Weekly on Saturday', 'phrase': 'every Saturday'},
        ],
      };

  @override
  List<Map<String, dynamic>> get chatMessages => messages;

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async => {'hasMore': false};

  @override
  Future<Map<String, dynamic>> whatsComing() async => {
        'rows': [
          {'detail': 'The day-before message on Friday at 10 AM, with the address and what to bring'},
        ],
        'muted': false,
      };

}

Map<String, dynamic> _eventBuild() => {
      'id': 1,
      'title': "Priya's surprise 40th birthday dinner at the rooftop place",
      'lifecycle': 'dated',
      'lifecycle_next': '2026-09-19',
      'lifecycle_label': 'Sat 19 Sep',
      'lifecycle_param': '2026-09-19',
      'place_vote': false,
    };

Map<String, dynamic> _eventDetails() => {
      'location': {'name': 'The Rooftop', 'address': '1200 Very Long Street Name Avenue, Apartment 14B, Springfield'},
      'arrival_note': 'Buzz 14B and take the lift to the top floor – the stairs are locked after 6 PM',
      'start_time': '19:30',
      'end_time': '23:00',
      'capacity': 24,
      'plus_ones_max': 1,
      'rsvp_deadline': '2026-09-17',
      'cost_per_person': 35,
      'guest_privacy': 'going',
      'guest_list': 'going',
      'photo_approval': true,
      'setting': 'in_person',
      'channel': 'in_person',
      'time_zone': 'Europe/London',
      'archetype': 'gathering',
      'outcome_kind': 'headcount',
      'outcome_kind_effective': 'headcount',
      'outcome_target': 20,
      'share_with': 'friends',
    };

List<Map<String, dynamic>> _chat() {
  final now = DateTime.now().toUtc();
  String ago(int m) => now.subtract(Duration(minutes: m)).toIso8601String();
  return [
    {'id': 1, 'body': 'Can I bring my partner? They just got back into town.', 'inserted_at': ago(90), 'user_id': 7, 'sender_key': '7', 'sender': {'signature_name': 'Samantha Okonkwo-Richardson'}},
    {'id': 2, 'body': 'Of course – plus ones are open until Thursday.', 'inserted_at': ago(80), 'user_id': 1, 'sender_key': '1', 'sender': {'signature_name': 'Priya'}},
    {'id': 3, 'body': 'Rain likely after 4 PM on Saturday – bring a jacket.', 'inserted_at': ago(30), 'kind': 'mimi', 'sender': {'mimi': true}},
  ];
}

Map<String, dynamic> _desk() => {
      'phase': 'closing_in',
      'subtitle': "Sat 20 Sep · 18 going · Priya's surprise 40th birthday dinner",
      'note': "18 are going and 6 haven't answered with RSVPs closing Thursday. Nobody has claimed drinks or the turkey yet.",
      'headline': '2 things to sort',
      'section': 'Still needs doing',
      'rows': [
        {'id': 'chase', 'icon': 'clock', 'title': "6 people still haven't answered the invitation", 'detail': 'RSVPs close Thursday night', 'label': 'Nudge', 'primary': true, 'urgent': true, 'action': {'kind': 'nudge', 'audience': 'not_responded'}},
        {'id': 'unclaimed:drinks', 'icon': 'hand', 'title': 'Drinks and the turkey are unclaimed', 'detail': 'On the bring list', 'label': 'Ask', 'urgent': true, 'action': {'kind': 'nudge'}},
        {'id': 'weather', 'family': 'weather', 'icon': 'cloud-rain', 'title': 'Rain likely Saturday afternoon', 'detail': '70% after 4pm', 'label': 'Tell them', 'action': {'kind': 'blast'}},
      ],
      'concerns': [],
      // ASSISTANT-BLUEPRINT (Sep 21 2026): Needs you, Coming up, Done, the
      // jobs and the handling card, as `BuildChannel.Mimi.desk_parts/5` sends
      // them. Long words on purpose – the 3.1x pass is the point.
      'needs': [
        // BLUR (Sep 27 2026): a held photo Mimi blurred – both pictures,
        // labelled, and three answers under a long name at 3.1x.
        {
          'id': 'screen:41',
          'family': 'screen',
          'icon': 'camera',
          'title': 'Mimi held back a photo from Samantha Okonkwo-Richardson',
          'detail': 'A brand logo on a shirt – your rule says no brands. Mimi blurred that part – nobody else sees either until you say.',
          'label': 'Decide',
          'action': {
            'kind': 'screen',
            'screening_id': 41,
            'subject': 'photo',
            'member_key': '7',
            'options': [
              {'value': 'blur', 'label': 'Share blurred'},
              {'value': 'show', 'label': 'Share the original'},
              {'value': 'hide', 'label': 'Keep hidden'},
            ],
            'image': 'https://img.example/boat.jpg',
            'blurred_image': 'https://img.example/boat-blurred.jpg',
          },
        },
        {
          'id': 'maybes:5',
          'family': 'maybes',
          'icon': 'users',
          'title': '4 maybes – ask them to decide?',
          'detail': '18 going, 4 maybe, 5 days out.',
          'label': 'Heads-up',
          'words': "Priya's surprise 40th is on Saturday – can you let us know by tonight whether you're in? It helps us plan the table.",
          'to': 'the maybes',
          'action': {'kind': 'blast', 'audience': 'maybe', 'topic': 'maybes', 'draft': "Priya's surprise 40th is on Saturday – can you let us know by tonight whether you're in?", 'voice': 'host'},
        },
        {
          'id': 'questions:private:7',
          'family': 'questions',
          'icon': 'hand',
          'title': 'Samantha left you a note with their RSVP',
          'detail': 'Samantha: “Can I bring my partner?”',
          'label': 'Reply',
          'words': 'Plus ones are welcome – add their name when you answer so we can set a place for them.',
          'action': {
            'kind': 'act',
            'verb': 'reply_private',
            'args': {'key': '7', 'name': 'Samantha Okonkwo-Richardson', 'question': 'Can I bring my partner? They just got back into town and would love to come along.'},
            'draft': 'Plus ones are welcome – add their name when you answer so we can set a place for them.',
            'voice': 'host',
          },
        },
        {'id': 'chase', 'icon': 'clock', 'title': "6 people still haven't answered the invitation", 'detail': 'RSVPs close Thursday night', 'label': 'Nudge', 'primary': true, 'urgent': true, 'action': {'kind': 'nudge', 'audience': 'not_responded'}},
        {'id': 'unclaimed:drinks', 'icon': 'hand', 'title': 'Drinks and the turkey are unclaimed', 'detail': 'On the bring list', 'label': 'Ask', 'urgent': true, 'action': {'kind': 'nudge'}},
      ],
      'handling': {'handle': 3, 'ask': 5, 'off': 1, 'all': false},
      'coming': {
        'dated': [
          {'key': 'projected:roundup:x', 'job': 'roundup', 'kind': 'projected', 'state': 'planned', 'title': 'The plan for tomorrow', 'words': null, 'note': 'Mimi writes it the day before, from how things stand then.', 'audience': 'everyone coming', 'recipients': 18, 'at': DateTime.now().add(const Duration(hours: 3)).toUtc().toIso8601String(), 'by': 'mimi', 'can': <String>[], 'always': false},
          {'key': 'arc:d1:x', 'id': null, 'job': 'arc', 'kind': 'scheduled', 'state': 'planned', 'title': "⏰ Priya's surprise 40th birthday dinner is tomorrow", 'words': "Priya's surprise 40th is tomorrow at 7 PM – see you at the rooftop place on Wilson.", 'note': 'Mimi adds the time and place.', 'audience': 'everyone coming', 'recipients': 18, 'at': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(), 'by': 'countdown', 'can': ['stop', 'edit'], 'always': true},
          {'key': 'send:4', 'id': 4, 'job': 'yours', 'kind': 'yours', 'state': 'planned', 'title': 'Leftovers are at mine on Sunday if anyone wants a plate', 'words': 'Leftovers are at mine on Sunday if anyone wants a plate – bring a box.', 'audience': 'everyone', 'at': DateTime.now().add(const Duration(days: 4)).toUtc().toIso8601String(), 'by': 'you', 'can': ['stop'], 'always': false},
          {'key': 'chase:week_out:x', 'job': 'chase', 'kind': 'scheduled', 'state': 'stopped', 'title': 'A reminder to whoever hasn\'t answered', 'words': 'Quick one – are you in?', 'audience': "whoever hasn't answered", 'recipients': 6, 'at': DateTime.now().add(const Duration(days: 4, hours: 1)).toUtc().toIso8601String(), 'by': 'mimi', 'can': ['resume'], 'always': false},
        ],
        'if': [
          {'job': 'waitlist', 'when': 'A seat opens', 'then': "The next person waiting is let in, 10 minutes after you're told", 'position': 'handle'},
          {'job': 'questions', 'when': "Someone asks something you've answered before", 'then': 'Mimi gets your answer ready for you to send', 'position': 'ask'},
        ],
      },
      'done': [
        {'id': 11, 'key': 'concern:chase:q', 'job': 'chase', 'state': 'sent', 'title': "Nudged 5 who hadn't answered", 'words': 'Quick one – are you in for Saturday?', 'result': 'Your chase words', 'audience': "whoever hasn't answered", 'recipients': 5, 'sent_at': DateTime.now().subtract(const Duration(hours: 20)).toUtc().toIso8601String(), 'fixable': true, 'measured': '3 answered since', 'by': 'mimi'},
        {'id': 12, 'key': 'concern:transport:x', 'job': 'transport', 'state': 'sent', 'title': "Asked who's driving to Priya's surprise 40th birthday dinner", 'words': '3 still need a lift – if you are driving, say so.', 'result': 'To everyone coming', 'sent_at': DateTime.now().subtract(const Duration(hours: 2)).toUtc().toIso8601String(), 'fixable': false, 'measured': null, 'by': 'mimi'},
        // MESSAGES-PLAN: a host's own send, beside Mimi's, with who sent it.
        {'id': 'sent:b-1', 'key': 'sent:b-1', 'job': 'host_send', 'kind': 'host', 'state': 'sent', 'title': "Message to who's going", 'words': 'Bring a jacket, it gets cold on the roof after sunset.', 'result': 'Sent by Priyanka Ramaswamy-Okonkwo', 'audience': 'going', 'sent_at': DateTime.now().subtract(const Duration(hours: 3)).toUtc().toIso8601String(), 'fixable': false, 'by': 'host', 'by_name': 'Priyanka Ramaswamy-Okonkwo'},
      ],
      'jobs': [
        {'id': 'watch:chase', 'title': "People who haven't answered", 'detail': 'Nudges whoever has not answered, in your words.', 'area': 'people', 'enabled': true, 'pausable': true, 'words': true, 'audience': 'guests', 'position': 'ask', 'positions': ['off', 'ask', 'handle']},
        {'id': 'watch:waitlist', 'title': 'The waitlist', 'detail': 'Lets the next person in when a seat opens.', 'area': 'people', 'enabled': true, 'pausable': true, 'audience': 'guests', 'position': 'handle', 'positions': ['off', 'ask', 'handle']},
        {'id': 'watch:questions', 'title': 'Questions guests ask', 'detail': 'Answers from your saved answers.', 'area': 'people', 'enabled': true, 'pausable': true, 'audience': 'guests', 'position': 'ask', 'positions': ['off', 'ask', 'handle']},
        {'id': 'watch:announce', 'title': 'Telling people about changes', 'detail': 'A short note to everyone after you change the day, time or place.', 'area': 'day', 'enabled': true, 'pausable': false, 'audience': 'guests', 'position': 'handle', 'positions': ['ask', 'handle']},
        {'id': 'arc', 'title': 'The countdown', 'detail': 'A week out, the day before and on the day.', 'area': 'day', 'enabled': true, 'pausable': true, 'words': true, 'audience': 'guests', 'position': 'on', 'positions': ['off', 'on']},
        {'id': 'news:guestbook', 'title': 'Guestbook signatures', 'detail': 'Tells you when someone signs.', 'area': 'page', 'enabled': true, 'pausable': true, 'audience': 'you', 'position': 'on', 'positions': ['off', 'on']},
        {'id': 'auto:once:d1', 'title': 'Close the poll and tell everyone who voted', 'detail': "Queued by something on your event. It happens once, then it's gone.", 'area': 'built', 'enabled': true, 'pausable': false, 'cancellable': true, 'position': 'on', 'positions': <String>[]},
      ],
      'usual': null,
      'hints': ['Tell me if nobody claims turkey by Friday'],
      'manager': {
        'act': {'on': true, 'waitlist': true},
        'shape': {'on': false},
        'log': [
          {'auto': true, 'summary': 'Let Sam off the waitlist into the open seat', 'at': DateTime.now().toIso8601String()},
        ],
      },
      'running': [
        for (final (id, title, kind, area) in [
          ('watch:chase', "People who haven't answered", 'watch', 'people'),
          ('watch:waitlist', 'The waitlist', 'watch', 'people'),
          ('watch:weather', 'The weather on the day', 'watch', 'day'),
          ('watch:transport', 'Rides for people who need one', 'watch', 'bring'),
          ('news:guestbook', 'Guestbook signatures', 'news', 'page'),
          ('alert:9', 'When 20 people are going, close RSVPs', 'alert', 'yours'),
          // AUTOMATIONS: one the host set up on the desk, beside their alert.
          ('auto:scheduled:s1', 'Every Monday morning, put the header back to Priya’s surprise 40th', 'automation', 'yours'),
        ])
          {'id': id, 'title': title, 'detail': 'What it does, in one line that is long enough to wrap.', 'kind': kind, 'enabled': true, 'pausable': true, 'cadence': 'daily', 'audience': kind == 'watch' ? 'guests' : 'you', 'author': area == 'yours' ? 'you' : 'platform', 'area': area},
        // UX-AUDIT-10 H1 / L1 — the two kinds the list never had, and the meta
        // line's fourth clause ("guests hear this"). Both are here so the
        // overflow check covers them at 3.1x on the narrowest device.
        {
          'id': 'auto:condition:0',
          'title': 'Your order is up – come to the window!',
          'detail': 'Built into your event when you described it.',
          'kind': 'automation',
          'enabled': true,
          'pausable': true,
          'words': true,
          'audience': 'guests',
          'cadence': 'when orders status becomes ready',
          'author': 'mimi',
          'area': 'built',
        },
        {
          'id': 'auto:once:d1',
          'title': 'Close the poll and tell everyone who voted',
          'detail': "Queued by something on your event. It happens once, then it's gone.",
          'kind': 'automation',
          'enabled': true,
          'pausable': false,
          'cancellable': true,
          'words': false,
          'audience': 'you',
          'cadence': 'in 2 hours',
          'author': 'mimi',
          'area': 'built',
        },
      ],
      // UX-AUDIT-10 M1 — the words the page itself sends, in the group under
      // the standing notices.
      'page_words': [
        {
          'id': 'auto:action:decline_offer',
          'title': 'Turn it down',
          'detail': 'One message, when somebody taps “Turn it down”.',
        },
        {
          'id': 'auto:action:assign_slot',
          'title': 'Give them a slot in the running order',
          'detail': 'One message, when somebody taps “Give them a slot in the running order” – including one by email.',
        },
      ],
      'areas': [
        {'id': 'people', 'title': "Who's coming", 'detail': "Answers, the waitlist, questions and anyone who hasn't replied"},
        {'id': 'bring', 'title': 'What people bring', 'detail': 'The bring list, rides and what people need'},
        {'id': 'day', 'title': 'The day', 'detail': 'The countdown, the forecast, changes and the plan for tomorrow'},
        {'id': 'page', 'title': 'The page', 'detail': "Photos, the guestbook and what's on the page"},
        {'id': 'built', 'title': 'Built into your event', 'detail': 'Schedules, reminders and the things that happen when your page changes'},
        {'id': 'yours', 'title': 'Watching for you', 'detail': ''},
      ],
      'watched': [
        {'family': 'weather', 'title': 'Rain on the day'},
      ],
      'ran': [],
      'chaseable': true,
      // `EventBrief`'s setup block — what intake read, as the desk's details
      // row and the setup dock both draw it. Both kinds of chip are here on
      // purpose: a fact wearing its own value is a statement to check, an
      // empty one is an invitation, and they are different widths.
      'setup': {
        'facts': _setupFacts(),
        'open': true,
      },
    };

/// `Autogenesis.SetupFacts.facts/1` for a dated, in-person gathering: every
/// key it wants, spelled the way the server spells them.
List<Map<String, dynamic>> _setupFacts() => [
      {'key': 'when', 'shape': 'dated', 'name': 'When', 'kind': 'when', 'value': _iso(DateTime.now().add(const Duration(days: 5))).split('T').first, 'label': 'Sat 20 Sep', 'prompt': 'Add a day', 'optional': false},
      {'key': 'time', 'shape': null, 'name': 'Start time', 'kind': 'time', 'value': '19:00', 'label': '7 PM', 'prompt': 'Add a start time', 'optional': false},
      {'key': 'place', 'shape': null, 'name': 'Where', 'kind': 'text', 'value': 'The rooftop place on Wilson', 'label': 'The rooftop place on Wilson', 'prompt': 'Add a place', 'optional': false},
      {'key': 'cost', 'shape': null, 'name': 'Cost', 'kind': 'money', 'value': null, 'label': null, 'prompt': 'Add a cost', 'optional': true},
      {'key': 'capacity', 'shape': null, 'name': 'Spots', 'kind': 'number', 'value': null, 'label': null, 'prompt': 'Limit the spots', 'optional': true},
      {
        'key': 'audience',
        'shape': null,
        'name': 'Who can see it',
        'kind': 'choice',
        'value': 'link',
        'label': 'Anyone with the link',
        'prompt': 'Choose who can see it',
        'optional': true,
        'options': [
          {'value': 'link', 'label': 'Anyone with the link'},
          {'value': 'invite_only', 'label': 'Invite-only'},
        ],
      },
    ];

/// A motif, as the build row carries it. Colours are ROLE NAMES in the fill
/// attributes — that is the whole contract `MotifPaint.paint` resolves, so a
/// fixture with literal hex in it would be testing nothing.
Map<String, dynamic> _motif(String id) => {
      'id': id,
      'hero': '<svg viewBox="0 0 120 74" xmlns="http://www.w3.org/2000/svg">'
          '<rect width="120" height="74" fill="surface"/>'
          '<circle cx="60" cy="37" r="26" fill="accent"/></svg>',
      'background': '<svg viewBox="0 0 120 74" xmlns="http://www.w3.org/2000/svg">'
          '<rect width="120" height="74" fill="surface"/></svg>',
    };

const _tokens = DesignTokens(
  accent: Color(0xFF2E7EA8),
  mode: ThemeModeChoice.auto,
  font: FontPairing.geometric,
  density: Density.comfortable,
  radius: RadiusScale.soft,
  surfaceFamily: SurfaceFamily.slate,
  brightness: Brightness.light,
);

const _darkTokens = DesignTokens(
  accent: Color(0xFF5BA8D6),
  mode: ThemeModeChoice.dark,
  font: FontPairing.geometric,
  density: Density.comfortable,
  radius: RadiusScale.soft,
  surfaceFamily: SurfaceFamily.slate,
  brightness: Brightness.dark,
);

Widget _deskPanel({FakeUserChannel? user, bool ideas = false}) {
  final svc = _FakeDeskSvc()
    ..isOwner = true
    ..desk = _desk();
  if (ideas) {
    // A gap row with its own "Add it", building – drawn on that row.
    (svc.desk!['needs'] as List).insert(0, {
      'id': 'shape:settle_up',
      'family': 'shape',
      'icon': 'coins',
      'title': 'A cost per person with nothing to settle it',
      'detail': 'Everyone is paying 35 and nobody can see who has',
      'label': 'Add it',
      'action': {'kind': 'add', 'card': 'settle_up'},
    });
    svc.pending = const [
      {'id': 'pa_0', 'label': 'Split what it cost and settle up', 'card': 'settle_up', 'status': 'applying'},
      {'id': 'pa_1', 'label': 'A bring list guests can claim', 'card': 'bring_list', 'status': 'planning'},
      {'id': 'pa_2', 'label': "A photo wall for after, with everyone's pictures", 'card': 'photo_wall', 'status': 'failed'},
    ];
    svc.offered = const [
      {'card': 'questions_box', 'title': 'A place for questions', 'blurb': 'Guests ask on the page, you answer once, everyone sees it – instead of the same question three times in the chat.', 'icon': '❓', 'phase': null},
      {'card': 'waitlist_cap', 'title': 'Cap the spots with a waitlist', 'blurb': 'When the spots run out, the next person joins a waitlist and moves up automatically.', 'icon': '🎟️', 'phase': 'before'},
      {'card': 'rsvp_plus_ones', 'title': 'RSVP with plus-ones and a headcount', 'blurb': "Going / maybe / can't, plus-ones, a live headcount – and the host can close answers or nudge who hasn't replied.", 'icon': '✅', 'phase': 'before'},
      {'card': 'date_poll', 'title': 'Let guests vote on the date', 'blurb': 'Candidate dates, one vote each per date, and you lock it in.', 'icon': '📅', 'phase': 'before'},
      {'card': 'agenda', 'title': 'A day-of schedule', 'blurb': 'What happens when, so nobody has to ask.', 'icon': '🗓️', 'phase': 'during'},
      {'card': 'scoreboard', 'title': 'A scoreboard or bracket', 'blurb': 'Keep score live, with the standings on the page.', 'icon': '🏆', 'phase': null},
      {'card': 'guestbook', 'title': 'A guestbook friends can sign', 'blurb': 'A few words from everyone, kept with the event.', 'icon': '📖', 'phase': 'after'},
    ];
  }
  return HostDeskPanel(
    svc: svc,
    tokens: _tokens,
    onIntent: (_) async {},
    onWatch: (p, c) async => 'set up',
    userSvc: user,
  );
}

// ── the person (RENDER-PLAN part 2) ─────────────────────────────────────────

FakeUserChannel _user() {
  final now = DateTime.now();
  return FakeUserChannel()
    ..profile = UserProfile(
      id: 1,
      email: 'priya.raghunathan-oconnell@example-long-domain.com',
      username: 'priya_raghunathan_oconnell',
      signatureName: 'Priya Raghunathan-O\'Connell',
    )
    ..buildList = _railRows()
    ..templateList = [
      for (final (slug, title, icon) in [
        ('potluck', 'Potluck dinner with a bring list', '🥘'),
        ('birthday', 'Surprise birthday party', '🎂'),
        ('book-club', 'Book club – pick the next date together', '📚'),
        ('camping-weekend', 'Camping weekend with rides and gear', '🏕️'),
        ('game-night', 'Game night', '🎲'),
      ])
        AppTemplate(slug: slug, title: title, icon: icon, description: 'A long enough description of what this occasion sets up for the host and guests.'),
    ]
    ..deliveries = [
      NotificationItem(id: 1, message: 'When 20 people are going: 20 people are going – RSVPs are now closed', insertedAt: now.subtract(const Duration(minutes: 5)), buildId: 1, buildTitle: "Priya's surprise 40th birthday dinner at the rooftop place", ruleId: 9),
      NotificationItem(id: 2, message: 'Rain likely after 4 PM on Saturday', insertedAt: now.subtract(const Duration(hours: 5)), buildId: 1, buildTitle: "Priya's surprise 40th", readAt: now),
    ]
    ..rules = [
      {
        'id': 9,
        'enabled': true,
        'event_shape': true,
        'display_text': 'When 20 people are going, close RSVPs and tell me',
        'source_prompt': 'tell me when 20 people are going and close RSVPs',
        'channels': ['in_app', 'push'],
        'fire_count': 2,
        'last_fired_at': now.toUtc().subtract(const Duration(hours: 2)).toIso8601String(),
        'on_fire_actions': [
          {'kind': 'close_rsvps'},
        ],
        'editable': {'semantic': true},
      },
    ]
    // AUTOMATIONS: the host's own page automation, as `list_automations`
    // shapes it – a schedule that changes the page, with their words.
    ..automations = {
      'scheduled': [
        {
          'id': 's1',
          'kind': 'scheduled',
          'enabled': true,
          'mode': 'time',
          'at_minute': 540,
          'every_minutes': 1440,
          'days': [1],
          'summary': 'Header back to Priya’s surprise 40th birthday dinner at the rooftop place',
          'cadence_label': 'Mondays at 9:00 AM',
          'by': 'host',
          'asked': 'every monday morning put the header back to what it was before we filled up',
        },
      ],
      'reminders': [],
      'conditions': [],
      'once': [],
    }
    ..requests = [
      FriendRequest(userId: 7, displayHandle: 'Samantha Okonkwo-Richardson', friendId: 70, signatureName: 'Samantha Okonkwo-Richardson'),
    ]
    ..unreadByBuild = {1: 2}
    ..messagesUnreadByBuild = {1: 3}
    ..unread = 1;
}

/// A button that opens a sheet or panel from inside the test's app, so the
/// real `show…` function builds the real frame around it.
Widget _opener(void Function(BuildContext ctx) open) => Builder(
      builder: (ctx) => Center(
        child: TextButton(onPressed: () => open(ctx), child: const Text('open')),
      ),
    );

// ── the event page (RENDER-PLAN part 3) ─────────────────────────────────────

/// A real template's page, served by the fake channel the way a joined
/// channel would: its AST in the look the SERVER gives it, its starting
/// state, and a build row whose lifecycle fits the template.
class _EventSvc extends _FakeDeskSvc {
  _EventSvc({required this.slug, required bool owner, bool dark = false})
      : page = _template(slug) {
    isOwner = owner;
    role = owner ? 'owner' : 'member';
    callerName = owner ? 'Priya' : 'Samantha';
    callerIdValue = owner ? 1 : 7;
    desk = _desk();
    // RENDER-PLAN part 4: `vibe` is expanded by the server; the fixture is
    // that expansion (autogenesis/scripts/dump_template_themes.exs).
    final theme = Map<String, dynamic>.from(
      (page['theme'] as Map?) ?? (_templateThemes[slug] as Map?) ?? const {},
    );
    if (dark) theme['mode'] = 'dark';
    page['theme'] = theme;
    buildMap = _buildRowFor(slug, page);
  }

  final String slug;
  final Map<String, dynamic> page;

  @override
  Map<String, dynamic>? get ast => page;

  @override
  Map<String, dynamic> get state => (page['state'] as Map?)?.cast<String, dynamic>() ?? const {};

  @override
  String? get appTitle => '${buildMap?['title'] ?? ''}';

  // RENDER-PLAN part 4: the real getter reads the PRIVATE build row, so
  // `$context.event` (NextUp's date, lifecycle, round) was blank on every
  // page drawn before this.
  @override
  Map<String, dynamic> get eventContext => eventContextFrom(details: details, build: buildMap, ast: page);

  // ── the page's other states (RENDER-PLAN part 4) ──
  bool cancelled = false;
  bool reconnecting = false;
  bool draft = false;
  Map<String, dynamic>? changes;

  @override
  bool get isCancelled => cancelled;

  @override
  String? get cancelledReason => cancelled ? 'The venue flooded – we will pick a new date together.' : null;

  @override
  bool get isReconnecting => reconnecting;

  // The real getter reads the private AST (so the guest naming dialog could
  // never open over a fake page): it asks whether the page names people.
  @override
  bool get identityMatters => jsonEncode(page).contains(r'$context.caller_name');

  @override
  bool get draftHasChanges => draft;

  @override
  DateTime? get draftTouchedAt => draft ? DateTime.now().subtract(const Duration(minutes: 12)) : null;

  @override
  int get changesSeq => changes == null ? 0 : 1;

  @override
  Map<String, dynamic>? get lastChanges => changes;

  // ── the setup dock's artwork section ──
  //
  // `motif` and `artwork` read the PRIVATE build row, so `buildMap` does not
  // reach them (the same trap `eventContext` above documents).

  @override
  Map<String, dynamic>? get motif => _motif('on-now');

  @override
  Map<String, dynamic>? get artwork => {'variant': 'ground', 'cover_image': null};

  @override
  Future<List<Map<String, dynamic>>> listMotifOptions() async => [
        for (var i = 0; i < 3; i++)
          {'index': i, 'id': 'alt-$i', 'preview': _motif('alt-$i')['hero']},
      ];

  /// SAVED LOOKS: apply_look, recorded with its door. The server stages it
  /// into an open draft; this answers the same way.
  final appliedLooks = <String>[];

  @override
  Future<({Map<String, dynamic>? theme, bool staged, bool waiting, String? error})> applyLook(int lookId, {required String door}) async {
    appliedLooks.add('$lookId:$door');
    return (theme: null, staged: draftActive, waiting: false, error: null);
  }

  /// The dock's look section: every preset, as the server's list_vibes sends
  /// them.
  @override
  Future<List<Map<String, dynamic>>> listVibes() async {
    final vibes = (jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map)['vibes'] as Map;
    vibesSuggested = vibes.keys.take(4).map((k) => '$k').toList();
    return [
      for (final e in vibes.entries.take(6)) {'id': '${e.key}', 'theme': Map<String, dynamic>.from(e.value as Map)},
    ];
  }
}

Map<String, dynamic> _template(String slug) =>
    ((jsonDecode(File('$backendSourceRoot/priv/templates/$slug.json').readAsStringSync()) as Map)['ast'] as Map)
        .cast<String, dynamic>();

final Map _templateThemes =
    (jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map)['templates'] as Map;

/// Every template the renderer can be asked to draw, by slug.
List<String> _templateSlugs() => (Directory('$backendSourceRoot/priv/templates').listSync().whereType<File>().map((f) => f.uri.pathSegments.last).where((n) => n.endsWith('.json')).map((n) => n.replaceAll('.json', '')).toList()..sort());

/// The build row a template would have: a TBD page votes on its date, a page
/// with rounds recurs, and everything else is dated a few days out.
Map<String, dynamic> _buildRowFor(String slug, Map<String, dynamic> page) {
  final next = _iso(DateTime.now().add(const Duration(days: 5)));
  final base = <String, dynamic>{
    'id': 1,
    'title': "Priya's surprise 40th birthday dinner at the rooftop place",
    'place_vote': false,
  };
  if (const {'date-poll', 'reunion'}.contains(slug)) {
    return {...base, 'lifecycle': 'tbd', 'lifecycle_label': 'Date to be decided'};
  }
  if (page['epochs'] != null) {
    return {
      ...base,
      'lifecycle': 'recurring',
      'lifecycle_param': 'weekly:thu',
      'lifecycle_next': next,
      'lifecycle_label': 'Weekly · Thu',
      'round': 3,
      'round_label': 'Round',
    };
  }
  return {...base, 'lifecycle': 'dated', 'lifecycle_next': next, 'lifecycle_param': next, 'lifecycle_label': 'Sat 19 Sep'};
}

class _SignedIn extends AuthState {
  _SignedIn(this.userId);
  final int userId;

  @override
  AuthResult? get current => AuthResult(token: 't', userId: userId, email: 'priya@example.com');
}

/// The guest list the People panel's tests read (`list_members`): the owner
/// and a co-host, a guest by link with no account who wrote to the hosts, and
/// account guests who can be made co-hosts.
Map<String, dynamic> get _peopleDirectory => {
  'members': [
    {'user_id': 1, 'signature_name': 'Priya', 'is_owner': true, 'rsvp': 'going'},
    {'user_id': 3, 'signature_name': 'Sam', 'is_cohost': true, 'rsvp': 'going', 'can_message': true},
    {'user_id': 'g:1', 'kind': 'participant', 'signature_name': 'Priyanka Ramaswamy-Okonkwo', 'rsvp': 'going', 'plus_ones': 1},
    {'user_id': 5, 'signature_name': 'Ben', 'rsvp': 'going', 'can_message': true},
    {'user_id': 6, 'signature_name': 'Cleo', 'rsvp': 'maybe', 'can_message': true},
    {'user_id': 'g:4', 'kind': 'participant', 'signature_name': 'Dan', 'rsvp': null},
  ],
  'banned': [],
  'bounced': [],
  'can_manage': true,
  'can_set_cohost': true,
};

List<Map<String, dynamic>> get _peopleThreads => [
      {'member_key': 'g:1', 'name': 'Priyanka Ramaswamy-Okonkwo', 'last': "I'm allergic to shellfish – is the paella safe? And is there a step at the door?", 'from': 'guest', 'at': DateTime.now().subtract(const Duration(minutes: 12)).toIso8601String(), 'waiting': true},
      {'member_key': '5', 'name': 'Ben', 'last': 'Of course – see you there!', 'from': 'host', 'at': DateTime.now().subtract(const Duration(hours: 5)).toIso8601String(), 'waiting': false},
    ];

/// The service behind the last [_eventPage], for a test that asserts on what
/// the page sent.
_EventSvc? _lastEventSvc;

Widget _eventPage({
  String slug = 'potluck',
  required bool owner,
  bool dark = false,
  FakeUserChannel? user,
  bool isNewBuild = false,
  void Function(_EventSvc svc)? setUp,
}) {
  final svc = _EventSvc(slug: slug, owner: owner, dark: dark);
  setUp?.call(svc);
  _lastEventSvc = svc;
  return ChangeNotifierProvider<AuthState>.value(
    value: _SignedIn(owner ? 1 : 7),
    child: MiniappScreen(
      socketClient: SocketClient.guest('surfaces'),
      userChannelSvc: user ?? _user(),
      buildId: 1,
      isOwner: owner,
      isNewBuild: isNewBuild,
      channelForTest: svc,
    ),
  );
}

// ── the wait screen (RENDER-PLAN parts 3–4) ─────────────────────────────────

/// The wait screen's user channel, answering in the SHAPE THE SERVER SENDS
/// (part 4; `build_look` in user_channel.ex, `SetupFacts.form/1`): a vibe's
/// full theme, all 23 presets, a motif hero SVG in role colours built from
/// repeated `<g transform>` tiles (never `<pattern>`), the artwork row, and
/// the details form grouped when / where / who. Part 3's stub had four
/// hand-made presets and no motif, form or artwork at all.
class _WaitUser extends FakeUserChannel {
  _WaitUser({this.cover = false});

  /// A photo cover instead of the drawn motif.
  final bool cover;

  static final Map _vibes = (jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map)['vibes'] as Map;

  static String _hero() {
    final tiles = StringBuffer();
    for (var row = 0; row < 3; row++) {
      for (var col = 0; col < 5; col++) {
        tiles.write('<g transform="translate(${col * 240},${row * 240}) scale(1.5)"><circle cx="60" cy="60" r="20" fill="none" stroke="accent" stroke-width="1.6" stroke-opacity="0.4"/></g>');
      }
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="720" viewBox="0 0 1200 720">'
        '<g opacity="0.85">$tiles</g>'
        '<g transform="translate(0,120) scale(4)"><circle cx="150" cy="50" r="42" fill="accent" fill-opacity="0.16"/>'
        '<path d="M110 60 q40 -40 80 0" stroke="accent2" stroke-width="6" fill="none"/></g></svg>';
  }

  @override
  Future<Map<String, dynamic>?> buildLook(int buildId) async => {
        'theme': Map<String, dynamic>.from(_vibes['warm-journal'] as Map? ?? _vibes.values.first as Map),
        'declared': <String, dynamic>{},
        'artwork': {
          'variant': cover ? 'photo' : 'subject',
          'hero_height': 240,
          'cover_image': cover ? 'https://example.com/covers/rooftop.jpg' : null,
        },
        'motif': cover
            ? null
            : {
                'id': 'potluck',
                'hero': _hero(),
                'background': null,
                'effect': null,
                'motion': null,
                'display': {'text': '40', 'role': 'accent', 'x': 50, 'y': 44, 'size': 62, 'rotate': -4, 'lines': ['40']},
                'palette': <String, dynamic>{},
                'palette_dark': <String, dynamic>{},
              },
        'vibes': [
          for (final e in _vibes.entries) {'id': '${e.key}', 'theme': Map<String, dynamic>.from(e.value as Map)},
        ],
      };

  @override
  Future<List<Map<String, dynamic>>> motifOptions(int buildId) async => const [];

  @override
  String? cardBeatFor(int buildId) => 'ready';

  @override
  String? cardUrlFor(int buildId) => null;

  @override
  Map<String, dynamic>? factsFor(int buildId) {
    Map<String, dynamic> fact(String key, String group, String name, String kind, Object? value, String? label, String prompt,
            {bool optional = false, List<Map<String, String>>? options}) =>
        {
          'key': key, 'group': group, 'name': name, 'kind': kind, 'value': value, 'label': label, 'prompt': prompt,
          'shape': key == 'when' ? 'dated' : null, 'optional': optional, 'options': ?options,
        };
    return {
      'build_id': buildId,
      'form': [
        fact('when', 'when', 'When', 'when', '2026-09-19', 'Sat 19 Sep', 'Add a day'),
        {...fact('time', 'when', 'Time', 'time', '19:30', '7:30 PM', 'Add a time'), 'end': '23:00'},
        fact('rsvp_by', 'when', 'RSVPs close', 'date', null, null, 'When RSVPs close', optional: true),
        fact('place', 'where', 'Where', 'text', 'The Rooftop, 1200 Very Long Street Name Avenue', 'The Rooftop, 1200 Very Long Street Name Avenue', 'Add a place'),
        fact('audience', 'who', 'Who can see it', 'choice', 'link', 'Anyone with the link', 'Choose who can see it', optional: true, options: [
          {'value': 'link', 'label': 'Anyone with the link'},
          {'value': 'invite_only', 'label': 'Invite-only'},
        ]),
        fact('plus_ones', 'who', 'Plus-ones', 'choice', 'any', 'Any plus-ones', 'Any plus-ones', optional: true, options: [
          {'value': 'any', 'label': 'Any plus-ones'},
          {'value': '0', 'label': 'No plus-ones'},
          {'value': '1', 'label': 'Up to 1'},
        ]),
        fact('capacity', 'who', 'Spots', 'number', 24, '24 spots', 'Add a limit', optional: true),
        fact('cost', 'who', 'Cost', 'money', null, null, 'Add a cost', optional: true),
      ],
    };
  }
}

/// RENDER-AND-LOOK (RENDER-PLAN): "no overflow" is not "reads well". With
/// RENDER=1 the fixed surfaces are drawn to goldens on the two devices where
/// they broke; an ordinary run skips this.
///   RENDER=1 flutter test test/platform_surfaces_render_test.dart --update-goldens
Future<void> _look(WidgetTester tester, String name, _Device d, {bool wide = false}) async {
  if (Platform.environment['RENDER'] != '1') return;
  final wanted = d.name == 'small-phone' || d.name == 'ios-a11y-largest' || (wide && d.name == 'web-wide');
  if (!wanted) return;
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/surface_${name}_${d.name}.png'));
}

/// The section titles as event_details_sheet.dart draws them (`_titles`).
const _sectionTitles = <EventSettingsSection, String>{
  EventSettingsSection.when: 'When',
  EventSettingsSection.where: 'Where',
  EventSettingsSection.who: 'Who',
  EventSettingsSection.memories: 'Memories',
  EventSettingsSection.chat: 'Messages',
  EventSettingsSection.reuse: 'Bigger changes',
  EventSettingsSection.reach: "Where it's shown",
};

/// A test that renders nothing passes the overflow check for the wrong reason,
/// so each screen test also proves it reached its screen. Content below the
/// fold of a lazy list is not built, so this scrolls the top-most scrollable
/// looking for it; on failure it names what IS on screen.
Future<void> _reach(WidgetTester tester, Finder f, String what) async {
  for (var i = 0; i < 25 && f.evaluate().isEmpty; i++) {
    final scrollables = find.byType(Scrollable).evaluate().toList();
    if (scrollables.isEmpty) break;
    await tester.drag(find.byWidget(scrollables.last.widget), const Offset(0, -300), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (f.evaluate().isEmpty) {
    final shown = find.byType(Text).evaluate().map((e) => (e.widget as Text).data ?? '').where((t) => t.isNotEmpty).take(60).join(' | ');
    fail('$what: not found. On screen: $shown');
  }
}

Future<void> _tap(WidgetTester tester, String text) async {
  final f = find.text(text);
  expect(f, findsWidgets, reason: 'expected "$text" on the screen');
  await tester.ensureVisible(f.last);
  await tester.pump();
  await tester.tap(f.last, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// A tap on the first text that CONTAINS [text] – for links that carry a
/// count ("Ideas (9)"), and rows below the fold.
Future<void> _tapContaining(WidgetTester tester, String text) async {
  final f = find.textContaining(text);
  if (f.evaluate().isEmpty) {
    await tester.dragUntilVisible(f, find.byType(ListView).first, const Offset(0, -200), maxIteration: 40);
  }
  expect(f, findsWidgets, reason: 'expected "$text" on the screen');
  await tester.ensureVisible(f.first);
  await tester.pump();
  await tester.tap(f.first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Autopilot: the button beside the tabs, which on a narrow desk is only
/// its glyph – found by its tooltip, the way a screen reader names it.
Future<void> _tapJobs(WidgetTester tester) async {
  final f = find.byTooltip('Autopilot');
  expect(f, findsWidgets, reason: 'expected the Jobs button');
  await tester.tap(f.first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  final f = find.byKey(key);
  expect(f, findsWidgets, reason: 'expected $key on the screen');
  // A switch that scrolls at large text keeps the CHOSEN segment in view
  // (`_SwitchScroll`), so another one can sit off its edge: scroll to it,
  // the way a person would.
  await tester.ensureVisible(f.first);
  await tester.pump();
  await tester.tap(f.first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tapText(WidgetTester tester, String text) async {
  final f = find.text(text);
  // The desk is a lazy ListView: a row below the fold is not built until it
  // is scrolled near, so find it by scrolling, the way a host would.
  if (f.evaluate().isEmpty) {
    await tester.dragUntilVisible(f, find.byType(ListView).first, const Offset(0, -200), maxIteration: 40);
  }
  expect(f, findsWidgets, reason: 'expected "$text" on the screen');
  await tester.ensureVisible(f.first);
  await tester.pump();
  await tester.tap(f.first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });

  for (final d in _devices) {
    testWidgets('home rail · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        EventRail(
          builds: _railRows(),
          onOpen: (_) {},
          onCreate: () {},
          wide: d.size.width >= 900,
        ),
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // THE RUNDOWN (owner, Sep 28 2026): the wide home's column – its title
    // with Open, the switch with counts, and each list – then the whole
    // Rundown full screen, at every size and text scale it can meet.
    testWidgets('home · rundown · ${d.name}', (tester) async {
      String at(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();
      final user = _user()
        ..openDecisions = [
          {
            'build_id': 1,
            'title': 'Priyanka Ramaswamy-Okonkwo’s surprise fortieth birthday dinner',
            'items': [
              {'id': 'maybes:1', 'title': '3 maybes – ask them to decide before the caterer needs the number?', 'family': 'maybes', 'severity': 'attention'},
              {'id': 'chase', 'title': "4 haven't answered", 'severity': 'attention'},
            ],
            'coming': [
              {'key': 'arc:d1', 'title': '⏰ The day-before reminder to everyone coming', 'at': at(const Duration(days: 1))},
            ],
          },
        ];
      final p = await _problems(
        tester,
        d,
        Row(children: [
          Expanded(child: HomeRundownColumn(userChannelSvc: user, socketClient: SocketClient.guest('rundown'))),
        ]),
        act: () async {
          await _tapKey(tester, const ValueKey('rundown-tab-coming'));
          await _tapKey(tester, const ValueKey('rundown-tab-alerts'));
          await _tapKey(tester, const ValueKey('rundown-open'));
          await tester.pump(const Duration(milliseconds: 400));
          // Narrower than three columns, the full screen opens on the list
          // the column showed and switches like it.
          if (d.size.width < 1000) await _tapKey(tester, const ValueKey('rundown-tab-needs'));
        },
      );
      await _reach(tester, find.textContaining('3 maybes'), 'the whole Rundown drew Needs you');
      expect(find.byTooltip('Back'), findsOneWidget, reason: 'the full screen, with its way back');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // THE DESK'S HEADER ENDS WHERE ITS ROWS DO (owner's screenshots, Sep 28
    // 2026): Autopilot moved up from the switch's row into the header, and
    // the switch runs the full width. Open – full size – is last (owner,
    // Sep 29 2026), so it ends where the switch does, on the title's line.
    testWidgets('event page · desk pane · header buttons line up · ${d.name}', (tester) async {
      if (d.size.width < 1200) return;
      final p = await _problems(tester, d, _eventPage(owner: true));
      await _reach(tester, find.byTooltip('Open the whole desk'), 'the desk pane drew');
      final open = tester.getRect(find.byTooltip('Open the whole desk'));
      expect(find.byTooltip('Autopilot'), findsOneWidget, reason: 'one Autopilot, in the header');
      final auto = tester.getRect(find.byTooltip('Autopilot'));
      final title = tester.getRect(find.text("Mimi's Desk"));
      expect((auto.center.dy - open.center.dy).abs(), lessThanOrEqualTo(1), reason: 'Autopilot is on the header row');
      expect(open.left, greaterThan(auto.right), reason: 'Open comes last, after Autopilot');
      expect((auto.height - open.height).abs(), lessThanOrEqualTo(1), reason: 'the same size as the round buttons beside it');
      // The desk's switch: the one in the column, beside the event.
      final tabs = find
          .byType(MimiSwitch<String>)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .firstWhere((r) => r.left > title.left - 40);
      expect((title.left - tabs.left).abs(), lessThanOrEqualTo(2), reason: 'the title starts where the switch does');
      expect((open.right - tabs.right).abs(), lessThanOrEqualTo(1), reason: 'Open ends where the switch does');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('host desk · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel());
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      // BLUR: the held photo shows as added and blurred, with Share blurred.
      await _reach(tester, find.text('Share blurred'), 'the blurred photo row drew');
      expect(find.byKey(const ValueKey('screen-image-As added')), findsOneWidget);
      expect(find.byKey(const ValueKey('screen-image-Blurred')), findsOneWidget);
      expect(find.text('Share the original'), findsOneWidget);
    });

    // IDEAS ON THE DESK (Sep 17 2026 – the chip rail left the page). Drawn
    // FULL, IN TWO GROUPS named for the event's pages (owner, Sep 25 2026):
    // seven ideas under "Add to Plans" and "Add to Memories", Plans' last four
    // behind "Show 4 more", one accepted idea still
    // building, one that failed (a long label, Try again and a close button
    // in one trailing Row), and a gap row whose own "Add it" is building –
    // at 3.1x text on a 320pt device. Real card words, because short ones
    // would not exercise the drop-under rule.
    testWidgets('host desk · ideas · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(ideas: true), act: () async {
        // Ideas sit in Needs you, under their own titles (owner, Sep 25 2026).
        await _tapText(tester, 'Show 4 more');
      });
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      // Group labels of the Needs you card (draft A, Sep 28 2026).
      for (final title in ['BEING ADDED', 'ADD TO PLANS', 'ADD TO MEMORIES']) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(find.textContaining('Ideas for '), findsNothing, reason: 'the old phase names are gone');
      expect(find.text('Let guests vote on the date'), findsOneWidget, reason: 'opened by Show 4 more');
      // The accepted gap card is not listed again under Ideas.
      expect(find.text('Split what it cost and settle up'), findsNothing);
      await _look(tester, 'desk_ideas', d);
    });

    // The gap row at the top, its own add building: "Adding…" in place of
    // its "Add it", where the host tapped it.
    testWidgets('host desk · add building on its row · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(ideas: true));
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      // At the largest text the row sits below the note: scroll to it.
      final adding = find.text('Adding…');
      if (adding.evaluate().isEmpty) {
        await tester.dragUntilVisible(adding, find.byType(ListView).first, const Offset(0, -200), maxIteration: 40);
      }
      expect(adding, findsWidgets);
      expect(find.text('Add it'), findsNothing);
    });

    // A desk with nothing to offer draws no Ideas heading at all.
    testWidgets('host desk · no ideas · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel());
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.textContaining('Add to '), findsNothing);
    });

    // The landing notice: words, Undo and Keep in one row, at 3.1x text on a
    // 320pt device, over a long card title.
    testWidgets('addition landed notice · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        Material(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: AdditionLandedCard(
                label: "RSVP with plus-ones and a headcount, and a nudge for who hasn't replied",
                tokens: _tokens,
                hold: const Duration(minutes: 1),
                onUndo: () async => null,
                onShow: () {},
                onGone: () {},
              ),
            ),
          ),
        ),
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.text('Undo'), findsOneWidget);
      await _look(tester, 'addition_landed', d);
    });

    // AI-DOOR-PLAN: the same card once guests have the event – the idea is in
    // the draft, so it says so and offers Look / Later, never Undo.
    testWidgets('addition waiting in the draft · ${d.name}', (tester) async {
      var looked = false;
      final p = await _problems(
        tester,
        d,
        Material(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: AdditionLandedCard(
                label: "RSVP with plus-ones and a headcount, and a nudge for who hasn't replied",
                tokens: _tokens,
                hold: const Duration(minutes: 1),
                heading: 'Waiting in your edits',
                waiting: true,
                onLook: () => looked = true,
                onUndo: () async => null,
                onGone: () {},
              ),
            ),
          ),
        ),
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.text('Waiting in your edits'), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(find.text('Later'), findsOneWidget);
      await _look(tester, 'addition_waiting', d);
      await tester.tap(find.text('Look'));
      await tester.pump();
      expect(looked, isTrue);
    });

    testWidgets('host desk conversation · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await tester.enterText(find.byType(TextField).last, "Who hasn't answered?");
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_conversation', d);
    });

    testWidgets('host desk · Autopilot · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () => _tapJobs(tester));
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      // Not everything is Mimi's on this desk, so the shortcut is offered.
      await _reach(tester, find.text('Let Mimi handle it all'), 'the jobs page opened');
      // Each job wears the server's positions, named as the host says them.
      final askMe = find.text('Ask me');
      for (var i = 0; i < 40 && askMe.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -200));
        await tester.pump();
      }
      expect(askMe, findsWidgets);
      expect(find.text('Tell me'), findsNothing);
      await _look(tester, 'desk_jobs', d);
    });

    // ASSISTANT-BLUEPRINT: the three tabs, each drawn full.
    testWidgets('host desk · coming up · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () => _tapText(tester, 'Coming up'));
      await _reach(tester, find.text('The plan for tomorrow'), 'Coming up drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_coming', d);
    });

    testWidgets('host desk · done · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () => _tapText(tester, 'Done'));
      await _reach(tester, find.text('3 answered since'), 'Done drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_done', d);
    });

    testWidgets('host desk · a planned send · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await _tapText(tester, 'Coming up');
        await _tapContaining(tester, 'is tomorrow');
        await _tapText(tester, 'Edit');
      });
      await _reach(tester, find.text('Always say it this way'), 'the line opened, editing');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_line', d);
    });

    testWidgets('host desk · answering a question · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () => _tapContaining(tester, 'Answer Samantha'));
      // A switch row now: the setting, the promise on the line under it.
      await _reach(tester, find.text("next time someone asks, it's ready for you to send"), 'the answer page opened');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_answer', d);
    });

    testWidgets('host desk · fixing what Mimi said · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await _tapText(tester, 'Done');
        await _tapText(tester, 'Fix');
      });
      await _reach(tester, find.text('Fix the wording'), 'the fix page opened');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('host desk · saved answers · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await _tapJobs(tester);
        await _tapText(tester, 'Your saved answers');
      });
      await _reach(tester, find.text('Approve all'), 'the saved answers drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_answers', d);
    });

    // THE WHOLE DESK ("Open" on a wide window): three columns. Only a wide
    // window ever opens it.
    if (d.size.width >= 900) {
      testWidgets('host desk · the whole desk · ${d.name}', (tester) async {
        final svc = _FakeDeskSvc()
          ..isOwner = true
          ..desk = _desk();
        final p = await _problems(
          tester,
          d,
          _opener((ctx) => showHostDeskFull(ctx, svc, tokens: _tokens, onIntent: (_) async {}, onWatch: (p, c) async => 'set up')),
          act: () => _tap(tester, 'open'),
        );
        await _reach(tester, find.text('The plan for tomorrow'), 'the three columns drew');
        // Five since the blurred photo row joined the fixture (Sep 27 2026).
        expect(find.text('Needs you · 5'), findsOneWidget);
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        await _look(tester, 'desk_full', d, wide: true);
      });
    }

    // LET MIMI HANDLE IT ALL (Sep 17 2026): the sheet's body, drawn full – the
    // button row beside "Not now" and seven previews, at 3.1x on 320pt – in the
    // event's colours and in the house colours of the wait screen.
    for (final tokens in [_tokens, null]) {
      testWidgets('handle it all sheet · ${tokens == null ? 'house' : 'event'} · ${d.name}', (tester) async {
        final p = await _problems(
          tester,
          d,
          Material(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: HandleAllBody(
                tokens: tokens,
                apply: () async => null,
                loadPreview: () async => const [
                  {'row': 'watch:chase', 'title': "People who haven't answered", 'text': 'Mimi, for Priya: Quick one – are you coming? Tap to answer, so we know who to expect.'},
                  {'row': 'watch:coverage', 'title': 'Something on the bring list nobody took', 'text': "Mimi, for Priya: Still need someone to bring a vegetarian dish – can you grab it? Label it and you're a hero."},
                  {'row': 'watch:weather', 'title': 'Bad weather on the day', 'text': "Mimi, for Priya: Heads up for Priya's surprise 40th: 70% chance of rain Saturday. Bring a layer or an umbrella."},
                  {'row': 'watch:waitlist', 'title': 'A spot opening for someone waiting', 'text': "A spot opened up – you're in for Priya's surprise 40th!"},
                  {'row': 'watch:questions', 'title': 'A question the details already answer', 'text': "Mimi here – It's Saturday at 7 PM."},
                  {'row': 'watch:announce', 'title': 'When you change the day, time or place', 'text': 'A short note to everyone saying what changed, sent a few minutes after your last edit.'},
                  {'row': 'watch:nudge', 'title': 'People who took something on', 'text': "A private reminder to each of them, with what they said they'd bring."},
                ],
              ),
            ),
          ),
          act: () async => tester.pump(const Duration(milliseconds: 50)),
        );
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        expect(find.text('What guests may get from Mimi'), findsOneWidget);
        expect(find.textContaining('are you coming'), findsOneWidget);
        await _look(tester, 'handle_all_${tokens == null ? 'house' : 'event'}', d);
      });
    }

    testWidgets('host desk · activity · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await _tapText(tester, 'Done');
        await _tapText(tester, 'Everything that happened on this event');
      });
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // ── RENDER-PLAN part 2: the screens the matrix did not reach ──────────


    testWidgets('host desk · an alert page · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(user: _user()), act: () async {
        // AUTOMATIONS: the host's alerts are a group under Coming up now.
        await _tapText(tester, 'Coming up');
        await _tapText(tester, 'When 20 people are going, close RSVPs');
      });
      await _reach(tester, find.text('When 20 people are going, close RSVPs and tell me'), 'the alert page loaded its rule');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_alert', d);
    });

    testWidgets('host desk · an alert page · change it · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(user: _user()), act: () async {
        // AUTOMATIONS: the host's alerts are a group under Coming up now.
        await _tapText(tester, 'Coming up');
        await _tapText(tester, 'When 20 people are going, close RSVPs');
        final field = find.widgetWithText(TextField, 'Only once 25 are going');
        await tester.ensureVisible(field);
        await tester.enterText(field, 'only once 25 people are going');
        await _tap(tester, 'Change it');
      });
      await _reach(tester, find.text('If Turkey is still unclaimed on Fri 18 Sep'), 'the change preview drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // AUTOMATIONS (Sep 25 2026): the page one of the host's own automations
    // opens – the alert page's order, plus when it runs.
    testWidgets('host desk · an automation page · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(user: _user()), act: () async {
        await _tapText(tester, 'Coming up');
        await _tapText(tester, 'Every Monday morning, put the header back to Priya’s surprise 40th');
      });
      await _reach(tester, find.text('You asked: "every monday morning put the header back to what it was before we filled up"'), 'the automation page loaded its entry');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_automation', d);
    });

    // The compact 480px dialog form went (CLEANUP-PLAN §9 row 6); the page is
    // the one create shell. It now carries the When row under the sentence
    // (CREATE-PLAN §15, halved the same day – Who went back to the wait
    // screen), which is what this matrix holds at 320 px, 3.1x and dark.
    testWidgets('create · page · ${d.name}', (tester) async {
      final user = _user();
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showDialog<void>(
              context: ctx,
              builder: (_) => CreateAppDialog(svc: user, onUseTemplate: (_) {}),
            )),
        act: () => _tap(tester, 'open'),
      );
      // create_app_started queues a funnel flush on a 10s timer; a test
      // must not end with it pending.
      FunnelClient.instance.detach();
      expect(find.byType(CreateAppDialog), findsOneWidget, reason: 'create opened');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'create_page', d, wide: true);
    });

    testWidgets('create · browse occasions · ${d.name}', (tester) async {
      final user = _user();
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showDialog<void>(
              context: ctx,
              builder: (_) => CreateAppDialog(svc: user, onUseTemplate: (_) {}),
            )),
        act: () async {
          await _tap(tester, 'open');
          // The split screen shows both at once; below it, Browse is a switch.
          for (final label in const ['Browse', 'Browse occasions']) {
            if (find.text(label).evaluate().isNotEmpty) await _tap(tester, label);
          }
        },
      );
      FunnelClient.instance.detach();
      await _reach(tester, find.text('Game night'), 'the occasions drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    for (final host in const [true, false]) {
      final who = host ? 'host' : 'guest';
      testWidgets('messages · $who · everyone · ${d.name}', (tester) async {
        final svc = _FakeDeskSvc()..isOwner = host..callerIdValue = host ? 1 : 7;
        final user = _user();
        final p = await _problems(
          tester,
          d,
          _opener((ctx) => showEventPeople(context: ctx, channel: svc, userChannelSvc: user, buildId: 1, tokens: _tokens, currentUserId: host ? 1 : 7, guests: (_, _, _) => const SizedBox.shrink(), onCopyLink: () {}, section: PeopleSection.messages)),
          act: () => _tap(tester, 'open'),
        );
        await _reach(tester, find.textContaining('plus ones are open until Thursday'), 'the chat drew');
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        await _look(tester, 'messages_${who}_everyone', d, wide: true);
      });

    }

    // THE PEOPLE PANEL (owner, Sep 28 2026), opened from the event's one
    // People button: Guests on top (the link, the hosts, the guest list with
    // Invite on its title) and Messages under it, with Everyone · Co-hosts
    // inside once there is a co-host. On the wide window it stands in the
    // event's column, where the desk was.
    Future<void> openPeople(WidgetTester tester) async {
      await tester.tap(find.byTooltip('People').first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> tapTooltip(WidgetTester tester, String tip) async {
      expect(find.byTooltip(tip), findsWidgets, reason: 'expected the "$tip" button');
      await tester.tap(find.byTooltip(tip).last, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('people · host · guest list · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        _eventPage(owner: true, setUp: (s) => s
          ..directory = _peopleDirectory
          ..guestThreads = _peopleThreads),
        act: () async {
          await openPeople(tester);
          // Somebody is in, so a host lands on Messages; Guests is the row.
          await _tap(tester, 'Guests');
        },
      );
      await _reach(tester, find.text('WROTE TO YOU · 2'), 'the guest list drew');
      // The conversation is on the guest: their words on their own row.
      expect(find.textContaining('is the paella safe'), findsOneWidget);
      expect(find.text('Hosts · 2'), findsOneWidget, reason: 'the hosts head the half');
      expect(find.text('Add a co-host'), findsOneWidget, reason: "the hosts' card ends with the way to add one");
      expect(find.text('Guest list'), findsOneWidget);
      expect(find.byKey(const ValueKey('guest-list-invite')), findsOneWidget, reason: "Invite is on the list's title");
      expect(tester.getTopLeft(find.text('Hosts · 2')).dy < tester.getTopLeft(find.text('Guest list')).dy, isTrue, reason: 'the hosts above the list');
      // BESIDE A WIDE EVENT it stands in the column, in the desk's place –
      // not sliding in over it (owner, Sep 28 2026).
      final standing = find.ancestor(of: find.byType(EventPeoplePage), matching: find.byType(EventPanelEmbed));
      if (d.size.width >= 1200) {
        expect(standing, findsOneWidget, reason: 'People stands in the column');
        expect(find.text("Mimi's Desk"), findsNothing, reason: 'the desk steps aside while People is open');
      } else {
        expect(standing, findsNothing, reason: 'no column: it slides in over the event');
      }
      // No Message on a host's rows for guests – only on the co-host's.
      expect(find.descendant(of: find.byType(EventPanelPage).last, matching: find.byTooltip('Message')), findsOneWidget);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'people_host_guest_list', d, wide: true);
    });

    testWidgets('people · host · co-hosts · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        _eventPage(owner: true, setUp: (s) => s
          ..directory = _peopleDirectory
          ..hostChat = {'open': true, 'unread': 0}
          ..hostChatMessages = [
            {'id': 1, 'body': 'Who has the keys to the hall?', 'user_id': 3, 'name': 'Sam', 'at': DateTime.now().toUtc().toIso8601String()},
          ]),
        act: () async {
          await openPeople(tester);
          await _tap(tester, 'Co-hosts');
        },
      );
      await _reach(tester, find.text('Who has the keys to the hall?'), "the team's room drew, inside Messages");
      await _tap(tester, 'Guests');
      await _reach(tester, find.text('Add a co-host'), 'the team drew, on top of Guests');
      await _tap(tester, 'Add a co-host');
      await _reach(tester, find.text('Make co-host'), 'the adder drew, right under the team');
      expect(
        find.descendant(of: find.byKey(const ValueKey('cohost-adder')), matching: find.text('Priyanka Ramaswamy-Okonkwo')),
        findsNothing,
        reason: 'no account, so not somebody who can co-host',
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'people_host_cohosts_team', d, wide: true);
    });

    testWidgets('people · host · invite · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        _eventPage(owner: true),
        act: () async {
          await openPeople(tester);
          // The chat has something in it, so a host lands on Messages.
          await _tap(tester, 'Guests');
          await _tap(tester, 'More ways to share');
        },
      );
      await _reach(tester, find.text('Who can get in'), 'More ways to share drew');
      expect(find.text('Ways to share'), findsOneWidget);
      expect(find.text('Send invitations'), findsNothing, reason: "a host sends them from the guest list's Invite");
      expect(find.text("Where it's shown"), findsNothing, reason: 'a rule for getting in – Settings › Who');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'people_host_invite', d, wide: true);
    });

    // A GUEST'S PEOPLE: Messages first, the guest list behind its row, and –
    // beside a wide event – standing in the column under Alerts, where the
    // chat pane was.
    testWidgets('people · guest · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        _eventPage(owner: false, setUp: (s) => s..directory = _peopleDirectory),
        act: () async {
          // Beside a wide event the column may already stand open.
          if (find.byType(EventPeoplePage).evaluate().isEmpty) await tapTooltip(tester, 'Alerts and chat');
        },
      );
      await _reach(tester, find.text('Alerts and chat'), "the guest's panel drew");
      await _reach(tester, find.textContaining('plus ones are open until Thursday'), 'a guest lands on the chat');
      expect(find.byKey(const ValueKey('people-bar-alerts')), findsOneWidget, reason: 'Alerts is the row on top');
      if (d.size.width >= 1200) {
        expect(find.ancestor(of: find.byType(EventPeoplePage), matching: find.byType(EventPanelEmbed)), findsOneWidget,
            reason: "the guest's column is the one panel");
      }
      // Alerts opens as a half.
      await tester.tap(find.byKey(const ValueKey('people-bar-alerts')), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _reach(tester, find.byType(JustYouPanel), 'Alerts opened as a half');
      // Guests is a page the header opens.
      await tapTooltip(tester, 'Guests');
      await _reach(tester, find.text('Guest list'), 'the guest list drew, as its own page');
      expect(find.byKey(const ValueKey('guest-list-check-in')), findsNothing, reason: "checking people in is the hosts'");
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'people_guest', d, wide: true);
    });

    testWidgets('people · host · nobody yet · ${d.name}', (tester) async {
      final joined = jsonDecode(File('test/contract/join_host_dated.json').readAsStringSync());
      final p = await _problems(
        tester,
        d,
        _eventPage(owner: true, setUp: (svc) {
          svc.buildMap!['shareables'] = joined['reply']['build']['shareables'];
        }),
        act: () async {
          await openPeople(tester);
          await _tap(tester, 'Guests');
        },
      );
      await _reach(tester, find.text('The link'), 'Guests drew');
      expect(find.textContaining('Nobody yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('roster-invite')), findsOneWidget, reason: 'the empty list carries the one large Invite');
      expect(find.byKey(const ValueKey('guest-list-invite')), findsNothing, reason: 'not twice');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await tester.ensureVisible(find.byKey(const ValueKey('roster-invite')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('roster-invite')), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _reach(tester, find.text('More ways to invite'), 'the invite page drew, in the panel');
      await _look(tester, 'people_host_nobody_yet', d, wide: true);
      await _tap(tester, 'Posters & flyers');
      expect(find.text('Poster'), findsOneWidget);
      expect(find.text('Email'), findsOneWidget);
      await _tap(tester, 'Flyer');
      expect(find.text('US Letter'), findsOneWidget);
      await tapTooltip(tester, 'Back');
      expect(find.byKey(const ValueKey('invite-posters-flyers')), findsOneWidget);
    });

    // THE ONE COMPOSER (MESSAGES-PLAN): audiences only, a count on each.
    for (final (name, audience) in const [('host', null), ('opened_on_unpaid', 'unpaid')]) {
      testWidgets('compose · $name · ${d.name}', (tester) async {
        final svc = _FakeDeskSvc()
          ..isOwner = true
          ..callerIdValue = 1
          ..rsvp = {'counts': {'going': 18, 'maybe': 0, 'not_responded': 6, 'responded': 20, 'waiting': 2, 'not_voted': 4}};
        final p = await _problems(
          tester,
          d,
          _opener((ctx) => showAlertsComposeDialog(ctx, svc, initialAudience: audience, title: audience == null ? null : 'Remind who hasn\'t paid', items: audience == null ? const [] : const ['Ana', 'Ben', 'Cleo', 'Dev', 'Eli'])),
          act: () => _tap(tester, 'open'),
        );
        await _reach(tester, find.text('Who should get this?'), 'the composer drew');
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        await _look(tester, 'compose_$name', d, wide: true);
      });
    }

    // ALERTS (owner, Sep 25 2026): what reached a guest is the bolt's panel,
    // no longer a tab of Messages.
    testWidgets('alerts · guest · ${d.name}', (tester) async {
      final svc = _FakeDeskSvc()..isOwner = false..callerIdValue = 7;
      final user = _user();
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showEventAlerts(context: ctx, channel: svc, userChannelSvc: user, buildId: 1, tokens: _tokens)),
        act: () => _tap(tester, 'open'),
      );
      await _reach(tester, find.textContaining('The day-before message on Friday', findRichText: true), 'Alerts drew');
      expect(find.text('Alerts'), findsWidgets);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'alerts_guest', d);
    });

    // MESSAGES-PLAN (owner, Sep 25 2026): what a host sent is a row on Done,
    // beside Mimi's, marked with who sent it – no separate list behind a link.
    testWidgets('host desk · done · host sends · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _deskPanel(), act: () async {
        await _tapText(tester, 'Done');
      });
      await _reach(tester, find.textContaining('Sent by Priyanka', findRichText: true), 'the host send drew');
      expect(find.textContaining('by Mimi', findRichText: true), findsWidgets);
      expect(find.text('Messages you sent to some guests'), findsNothing);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'desk_done_host_sends', d);
    });

    testWidgets('event settings · summary · ${d.name}', (tester) async {
      final svc = _FakeDeskSvc()
        ..isOwner = true
        ..desk = _desk();
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showEventDetailsSheet(ctx, svc)),
        act: () => _tap(tester, 'open'),
      );
      await _reach(tester, find.byKey(const ValueKey('settings-bigger-changes')), 'the settings summary opened');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    for (final section in EventSettingsSection.values) {
      testWidgets('event settings · ${section.name} · ${d.name}', (tester) async {
        final svc = _FakeDeskSvc()
          ..isOwner = true
          ..desk = _desk();
        final p = await _problems(
          tester,
          d,
          _opener((ctx) => showEventSettingsSection(ctx, svc, section)),
          act: () => _tap(tester, 'open'),
        );
        await _reach(tester, find.text(_sectionTitles[section]!), 'the section page opened');
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
      });
    }

    testWidgets('you sheet · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(
          child: YouSheetBody(svc: _user(), onProfileSettings: () {}, onCommunity: () {}, onYourProfile: () {}),
        ),
      );
      // A header, and each row named for the screen it opens (Sep 27 2026).
      expect(find.text('You'), findsOneWidget);
      expect(find.text('Your profile'), findsOneWidget, reason: 'your own card, as people see it');
      expect(find.text('Profile settings'), findsOneWidget);
      expect(find.text('Community'), findsOneWidget);
      expect(find.text('People'), findsNothing);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'you_sheet', d);
    });

    testWidgets('alerts timeline · ${d.name}', (tester) async {
      final user = _user()
        ..invites = [
          {'id': 3, 'build_id': 2, 'build_title': 'Saturday morning neighbourhood clean-up and coffee', 'from_name': 'Samantha Okonkwo-Richardson', 'status': 'pending', 'inserted_at': DateTime.now().toUtc().toIso8601String()},
        ];
      // TEAMS-PLAN §2: an invitation to organize waits here like a friend
      // request, answered on its row.
      user.profile = user.profile!.copyWith(teams: [
        TeamSummary(
          id: 77,
          name: 'Lincoln High School Robotics and Engineering Club',
          state: 'invited',
          invitedBy: 'Samantha Okonkwo-Richardson',
          invitedAt: DateTime.now().subtract(const Duration(minutes: 3)),
        ),
      ]);
      final p = await _problems(
        tester,
        d,
        TimelineScreen(userChannelSvc: user, socketClient: SocketClient.guest('surfaces')),
      );
      await _reach(tester, find.textContaining('20 people are going'), 'the deliveries drew');
      await _reach(tester, find.byKey(const ValueKey('alerts-team-join-77')), 'the team invitation drew');
      expect(find.textContaining('asked you to organize events for Lincoln High School'), findsOneWidget);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'alerts_timeline', d);
    });

    // ── RENDER-PLAN part 3 ────────────────────────────────────────────────

    for (final owner in const [false, true]) {
      final who = owner ? 'owner' : 'guest';
      testWidgets('event page · $who · ${d.name}', (tester) async {
        final p = await _problems(tester, d, _eventPage(owner: owner));
        await _reach(tester, find.text('Are you coming?'), 'the event page drew');
        FunnelClient.instance.detach();
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        await _look(tester, 'event_page_$who', d, wide: true);
      });
    }

    testWidgets('event page · owner · dark · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: true, dark: true));
      await _reach(tester, find.text('Are you coming?'), 'the dark event page drew');
      FunnelClient.instance.detach();
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'event_page_owner_dark', d, wide: true);
    });

    for (final cover in const [false, true]) testWidgets('wait screen${cover ? ' · cover image' : ''} · ${d.name}', (tester) async {
      final user = _WaitUser(cover: cover)
        ..profile = _user().profile
        ..buildList = [
          Build.fromJson({'id': 42, 'title': "Priya's surprise 40th birthday dinner at the rooftop place", 'role': 'owner', 'status': 'generating'}),
        ];
      final p = await _problems(
        tester,
        d,
        BuildWaitScreen(svc: user, existing: user.buildList.first, fallbackWords: 'a surprise 40th birthday dinner on the roof'),
      );
      await _reach(tester, find.text('Style'), 'the look section drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'wait_screen${cover ? '_cover' : ''}', d);
    });

    testWidgets('profile settings · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(child: ProfileScreen(userChannelSvc: _user(), embedded: true)),
      );
      await _reach(tester, find.textContaining('priya_raghunathan_oconnell'), 'profile settings drew');
      FunnelClient.instance.detach();
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      // THE SUMMARY (owner, Sep 27 2026 – "the same treatment event settings
      // got"): every group titled, one row per page, and none of the pages'
      // controls standing open on it.
      for (final group in const ['About you', 'Your events', 'Teams', 'Account']) {
        await _reach(tester, find.text(group), 'the $group group');
      }
      await _reach(tester, find.byKey(const ValueKey('profile-row-privacy')), 'the Privacy row');
      expect(find.textContaining('On – people who know your email'), findsNothing, reason: 'on the Privacy page, not the summary');
      expect(find.byKey(const ValueKey('add-email-send')), findsNothing);
      await _look(tester, 'profile_settings', d);

      // Pronouns are who you are: with the username and the signature, in the
      // identity card (they were a row in Preferences).
      final edit = find.byTooltip('Edit').first;
      await tester.ensureVisible(edit);
      await tester.tap(edit, warnIfMissed: false);
      await tester.pump();
      expect(find.byKey(const ValueKey('profile-pronouns')), findsOneWidget);
    });

    // EACH PAGE, opened from its row: back to the summary, its name, its
    // controls – on every device, at every text size.
    for (final page in const ['email', 'payments', 'needs', 'social', 'privacy', 'language', 'look', 'places', 'public', 'zoom']) {
      testWidgets('profile settings · $page · ${d.name}', (tester) async {
        final p = await _problems(
          tester,
          d,
          MimiPanelTheme(child: ProfileScreen(userChannelSvc: _user(), embedded: true)),
          act: () async {
            final row = find.byKey(ValueKey('profile-row-$page'));
            await tester.ensureVisible(row);
            await tester.pump();
            await tester.tap(row, warnIfMissed: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
          },
        );
        FunnelClient.instance.detach();
        expect(find.byKey(const ValueKey('profile-page-back')), findsOneWidget, reason: 'the $page page opened');
        expect(find.byKey(const ValueKey('profile-row-privacy')), findsNothing, reason: 'the summary is behind it');
        if (page == 'privacy') {
          // WALK-LOG journey 6: the line said "Off" beside a switch that was on.
          expect(find.textContaining('On – people who know your email'), findsOneWidget);
          expect(find.textContaining('Off – people can still find you'), findsNothing);
          expect(find.byKey(const ValueKey('profile-blocked')), findsOneWidget);
        }
        if (page == 'look') {
          // One page for how your events look: the brand and the saved looks,
          // each its own titled group.
          expect(find.text('Your brand'), findsOneWidget);
          await _reach(tester, find.text('Your looks'), 'the saved looks on the same page');
        }
        expect(p, isEmpty, reason: '\n${p.join('\n')}');

        // Back is the summary again.
        await tester.tap(find.byKey(const ValueKey('profile-page-back')), warnIfMissed: false);
        await tester.pump();
        await _reach(tester, find.byKey(const ValueKey('profile-row-privacy')), 'back on the summary');
      });
    }

    // TEAMS-PLAN §2: a team's page and its organizers, from Profile settings.
    for (final sub in const [null, 'people']) {
      testWidgets('team page${sub == null ? '' : ' · $sub'} · ${d.name}', (tester) async {
        final user = _user()
          ..profile = _user().profile!.copyWith(teams: const [
            TeamSummary(id: 77, name: 'Lincoln High School Robotics and Engineering Club', role: 'owner', organizers: 3),
          ])
          ..teamDetail = {
            'id': 77,
            'name': 'Lincoln High School Robotics and Engineering Club',
            'handle': 'lincoln_high_school_robotics',
            'url': 'https://mimi.example/lincoln_high_school_robotics',
            'role': 'owner',
            'state': 'active',
            'brand': <String, dynamic>{},
            'people': [
              {'member_id': 1, 'user_id': 1, 'name': "Priya Raghunathan-O'Connell", 'role': 'owner', 'state': 'active', 'you': true},
              {'member_id': 2, 'user_id': 2, 'name': 'Samuel Okonkwo-Fitzgerald', 'role': 'organizer', 'state': 'active', 'you': false},
              {'member_id': 3, 'user_id': null, 'name': 'jordan.a.very.long.address@students.lincolnhighschool.edu', 'role': 'organizer', 'state': 'invited', 'you': false},
            ],
            'events': 4,
            'public_page': false,
          };
        final p = await _problems(
          tester,
          d,
          MimiPanelTheme(child: ProfileScreen(userChannelSvc: user, embedded: true)),
          act: () async {
            final row = find.byKey(const ValueKey('profile-team-77'));
            await tester.ensureVisible(row);
            await tester.pump();
            await tester.tap(row, warnIfMissed: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            if (sub != null) {
              final open = find.byKey(ValueKey('team-row-$sub'));
              await tester.ensureVisible(open);
              await tester.pump();
              await tester.tap(open, warnIfMissed: false);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 300));
            }
          },
        );
        FunnelClient.instance.detach();
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        if (sub == null) {
          await _reach(tester, find.byKey(const ValueKey('team-row-people')), 'the team page drew');
        } else {
          await _reach(tester, find.byKey(const ValueKey('team-invite-email')), 'the organizers page drew');
        }
        await _look(tester, 'team_page${sub == null ? '' : '_$sub'}', d);
      });
    }

    // TEAMS-PLAN §1: the domain door, for somebody with no account.
    testWidgets('domain door · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        DomainDoorScreen(
          domain: 'students.lincolnhighschool.edu',
          askName: true,
          eventTitle: 'The spring science fair and robotics showcase',
          sendCode: (_, e) async => e,
          verify: (_, _) async {},
          otherWayLabel: 'Sign in instead',
          onOtherWay: () async {},
        ),
      );
      FunnelClient.instance.detach();
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _reach(tester, find.byKey(const ValueKey('door-send')), 'the door drew');
      await _look(tester, 'domain_door', d);
    });

    testWidgets('community · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(child: FriendsScreen(userChannelSvc: _user(), embedded: true)),
      );
      await _reach(tester, find.textContaining('Samantha Okonkwo-Richardson'), 'the request drew');
      FunnelClient.instance.detach();
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'community', d);
    });

    // THE YOU SCREEN (owner, Sep 27 2026): Profile settings and Community
    // side by side on a desktop, one at a time with a switch in between, and
    // one column titled by itself on a device.
    for (final pane in YouPane.values) {
      testWidgets('you screen · ${pane.name} · ${d.name}', (tester) async {
        final p = await _problems(tester, d, YouScreen(svc: _user(), initial: pane));
        FunnelClient.instance.detach();
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        final w = d.size.width;
        if (w >= kFrameSplitBreakpoint) {
          expect(find.text('You'), findsOneWidget);
          // UNFRAMED (Sep 27 2026): each column names itself with the house
          // column title, not a small-caps frame label.
          expect(find.text('Profile settings'), findsOneWidget, reason: 'both columns stand open');
          expect(find.text('Community'), findsOneWidget);
          expect(find.byType(MimiColumnTitle), findsNWidgets(2));
          expect(find.text('PROFILE SETTINGS'), findsNothing);
          expect(find.byKey(const ValueKey('you-switch')), findsNothing);
        } else if (w >= kYouScreenWide) {
          expect(find.text('You'), findsOneWidget);
          expect(find.byKey(const ValueKey('you-switch')), findsOneWidget, reason: 'one column at a time, and the switch');
        } else {
          final title = pane == YouPane.profile ? 'Profile settings' : 'Community';
          expect(find.text(title), findsWidgets, reason: 'a device titles the screen by its column');
          expect(find.byKey(const ValueKey('you-switch')), findsNothing);
        }
        // YOUR PROFILE (Sep 27 2026): your own card, from the top row wherever
        // Profile settings is on screen.
        expect(
          find.byKey(const ValueKey('you-see-profile')),
          pane == YouPane.profile || w >= kFrameSplitBreakpoint ? findsOneWidget : findsNothing,
        );
        if (pane == YouPane.community || w >= kFrameSplitBreakpoint) {
          await _reach(tester, find.textContaining('Samantha Okonkwo-Richardson'), 'the community drew');
        } else {
          await _reach(tester, find.textContaining('priya_raghunathan_oconnell'), 'profile settings drew');
        }
        await _look(tester, 'you_${pane.name}', d, wide: true);
      });
    }

    // THE HOUSE IN DARK MODE (HOUSE-PALETTE-PLAN part 2): the account's
    // switch on, each platform screen drawn again at every size and text
    // scale – and proved to be in the dark look, so a screen that never
    // installed the house scope cannot pass in light.
    void inDark(WidgetTester tester, Finder f, String what) {
      expect(f, findsWidgets, reason: what);
      expect(tester.element(f.first).house.dark, isTrue, reason: '$what is in the dark look');
    }

    testWidgets('home rail · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        EventRail(builds: _railRows(), onOpen: (_) {}, onCreate: () {}, wide: d.size.width >= 900),
        houseDark: true,
      );
      inDark(tester, find.byType(EventRail), 'the rail');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'home_rail_dark', d, wide: true);
    });

    testWidgets('home · rundown · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        Row(children: [
          Expanded(child: HomeRundownColumn(userChannelSvc: _user(), socketClient: SocketClient.guest('rundown'))),
        ]),
        houseDark: true,
        act: () => _tapKey(tester, const ValueKey('rundown-open')),
      );
      inDark(tester, find.byTooltip('Back'), 'the whole Rundown');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('you sheet · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(
          child: YouSheetBody(svc: _user(), onProfileSettings: () {}, onCommunity: () {}, onYourProfile: () {}),
        ),
        houseDark: true,
      );
      inDark(tester, find.text('Profile settings'), 'the You sheet');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'you_sheet_dark', d);
    });

    testWidgets('alerts timeline · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        TimelineScreen(userChannelSvc: _user(), socketClient: SocketClient.guest('surfaces')),
        houseDark: true,
      );
      await _reach(tester, find.textContaining('20 people are going'), 'the deliveries drew');
      inDark(tester, find.textContaining('20 people are going'), 'the alerts');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('profile settings · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(child: ProfileScreen(userChannelSvc: _user(), embedded: true)),
        houseDark: true,
      );
      FunnelClient.instance.detach();
      // THE SWITCH ITSELF: its own titled group, on.
      await _reach(tester, find.text('Appearance'), 'the Appearance group');
      await _reach(tester, find.text('Dark mode'), 'the Dark mode switch');
      inDark(tester, find.text('Dark mode'), 'Profile settings');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'profile_settings_dark', d);
    });

    testWidgets('community · house dark · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        MimiPanelTheme(child: FriendsScreen(userChannelSvc: _user(), embedded: true)),
        houseDark: true,
      );
      await _reach(tester, find.textContaining('Samantha Okonkwo-Richardson'), 'the request drew');
      FunnelClient.instance.detach();
      inDark(tester, find.textContaining('Samantha Okonkwo-Richardson'), 'Community');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('you screen · house dark · ${d.name}', (tester) async {
      final p = await _problems(tester, d, YouScreen(svc: _user(), initial: YouPane.profile), houseDark: true);
      FunnelClient.instance.detach();
      inDark(tester, find.byKey(const ValueKey('you-see-profile')), 'the You screen');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'you_profile_dark', d, wide: true);
    });

    testWidgets('create · page · house dark · ${d.name}', (tester) async {
      final user = _user();
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showDialog<void>(
              context: ctx,
              builder: (_) => CreateAppDialog(svc: user, onUseTemplate: (_) {}),
            )),
        houseDark: true,
        act: () => _tap(tester, 'open'),
      );
      FunnelClient.instance.detach();
      inDark(tester, find.byType(CreateAppDialog), 'New event');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'create_page_dark', d, wide: true);
    });

    // THE EVENT WALL: the account in dark mode, and the event page – and
    // everything the house draws inside it – keep the event's own look.
    testWidgets('event page · house dark stays out · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: true), houseDark: true);
      await _reach(tester, find.text('Are you coming?'), 'the event page drew');
      final inside = find.descendant(of: find.byType(MiniappScreen), matching: find.byType(Text));
      expect(inside, findsWidgets);
      for (final e in inside.evaluate()) {
        expect(e.getInheritedWidgetOfExactType<HouseColors>()?.palette.dark ?? false, isFalse,
            reason: 'the house dark look reached inside the event');
      }
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // Dark passes in an EVENT'S tokens: a host's dark event.
    testWidgets('host desk · dark · ${d.name}', (tester) async {
      final svc = _FakeDeskSvc()
        ..isOwner = true
        ..desk = _desk();
      final p = await _problems(
        tester,
        d,
        HostDeskPanel(svc: svc, tokens: _darkTokens, onIntent: (_) async {}, onWatch: (p, c) async => 'set up', userSvc: _user()),
        act: () => _tapJobs(tester),
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    testWidgets('messages · host · dark · ${d.name}', (tester) async {
      final svc = _FakeDeskSvc()..isOwner = true..callerIdValue = 1;
      final p = await _problems(
        tester,
        d,
        _opener((ctx) => showEventPeople(context: ctx, channel: svc, userChannelSvc: _user(), buildId: 1, tokens: _darkTokens, currentUserId: 1, guests: (_, _, _) => const SizedBox.shrink(), onCopyLink: () {}, section: PeopleSection.messages)),
        act: () => _tap(tester, 'open'),
      );
      await _reach(tester, find.textContaining('plus ones are open until Thursday'), 'the dark chat drew');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // ── RENDER-PLAN part 4: the event page's other states, and every template ──

    // MAKE IT YOURS – THE ONE PANEL (ONE-PANEL-PLAN, owner Sep 26 2026). The
    // pencil opens it: the event beside it is in edit mode (every block's own
    // tools, its words), the gear is gone, and Settings is one of its rows,
    // opening in the panel's own stack.
    testWidgets('event page · make it yours · the pencil · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: true), act: () async {
        await tester.tap(find.byTooltip('Make it yours').first, warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
      expect(tester.widgetList<AstRenderer>(find.byType(AstRenderer)).any((r) => r.editing), isTrue,
          reason: 'the event beside the panel is being edited');
      expect(find.byTooltip('Settings'), findsNothing, reason: 'no gear: Settings is the Details side of the panel');
      // EVERY BUTTON STAYS, edit mode included (owner, Sep 28 2026): another
      // one switches to it, the pencil puts the panel away.
      expect(find.byTooltip('People'), findsWidgets);
      expect(find.byTooltip("Mimi's Desk"), findsWidgets);
      expect(find.byTooltip('Make it yours'), findsWidgets);
      await _reach(tester, find.byKey(const ValueKey('panel-sides')), 'the pencil opened the panel');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'event_page_make_it_yours', d, wide: true);
      // The edit hint's snack bar (a device) sits over the panel; wait it out.
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(seconds: 1));

      // Settings is the panel's Details side (Sep 29 2026).
      await tester.tap(find.byKey(const ValueKey('panel-side-details')), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _reach(tester, find.byKey(const ValueKey('settings-bigger-changes')), 'Settings is the Details side');
      expect(tester.takeException(), isNull, reason: 'Settings drew clean in the panel');
      await _look(tester, 'event_page_make_it_yours_settings', d, wide: true);
      FunnelClient.instance.detach();
    });

    // ONE COLUMN, ONE BUTTON EACH (owner, Sep 28 2026). Beside a wide event
    // the pencil puts Make it yours away – the event centres, editing goes on
    // – and brings it back; the star puts the desk away and brings it back;
    // another button switches the column to it, leaving edit mode first.
    Future<void> tapTip(WidgetTester tester, String tip) async {
      await tester.tap(find.byTooltip(tip).first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    bool editing(WidgetTester tester) => tester.widgetList<AstRenderer>(find.byType(AstRenderer)).any((r) => r.editing);

    testWidgets('event page · the column · each button toggles its own · ${d.name}', (tester) async {
      if (d.size.width < 1200) return;
      final p = await _problems(tester, d, _eventPage(owner: true), act: () => tapTip(tester, 'Make it yours'));
      await _reach(tester, find.byKey(const ValueKey('panel-sides')), 'Make it yours stands in the column');
      expect(find.byTooltip('Close'), findsNothing, reason: 'nothing in the column closes itself');

      await tapTip(tester, 'Make it yours');
      expect(find.byKey(const ValueKey('panel-sides')), findsNothing, reason: 'put away: the event is centred');
      expect(editing(tester), isTrue, reason: 'still editing');
      await tapTip(tester, 'Make it yours');
      await _reach(tester, find.byKey(const ValueKey('panel-sides')), 'the pencil brought the column back');
      expect(editing(tester), isTrue);

      // Another button switches the column – nothing waits, so edit mode just ends.
      await tapTip(tester, 'People');
      await _reach(tester, find.byType(EventPeoplePage), 'People took the column');
      expect(editing(tester), isFalse, reason: 'edit mode ended on the way');
      expect(find.byTooltip('Close'), findsNothing);
      await tapTip(tester, 'People');
      expect(find.byType(EventPeoplePage), findsNothing, reason: 'its own button puts it away');
      expect(find.text("Mimi's Desk"), findsNothing, reason: 'the event is centred – nothing in the column');

      await tapTip(tester, "Mimi's Desk");
      await _reach(tester, find.text("Mimi's Desk"), 'the star brought the desk');
      await tapTip(tester, "Mimi's Desk");
      expect(find.text("Mimi's Desk"), findsNothing, reason: 'and puts it away');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await tester.pump(const Duration(seconds: 7));
      FunnelClient.instance.detach();
    });

    testWidgets('event page · the column · a guest\'s one button puts it away · ${d.name}', (tester) async {
      if (d.size.width < 1200) return;
      final p = await _problems(tester, d, _eventPage(owner: false), act: () async {
        if (find.byType(EventPeoplePage).evaluate().isEmpty) await tapTip(tester, 'Alerts and chat');
      });
      await _reach(tester, find.byType(EventPeoplePage), "the guest's column stands open");
      expect(find.byTooltip('Alerts'), findsNothing, reason: 'one button for Alerts and the chat');
      expect(find.byTooltip('People'), findsNothing);
      await tapTip(tester, 'Alerts and chat');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(EventPeoplePage), findsNothing, reason: 'it put the column away');
      await tapTip(tester, 'Alerts and chat');
      await _reach(tester, find.byType(EventPeoplePage), 'and brought it back');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
    });

    // SAVED LOOKS on Make it yours' Look page (it absorbed edit mode's Colors
    // & fonts sheet): the host's own looks FIRST in the strip (the default one
    // marked), one tap stages it with door make_it_yours, and Save this look
    // sends the theme the event wears now. House headings, never small caps.
    testWidgets('event page · make it yours · look page · your looks · ${d.name}', (tester) async {
      final vibes = (jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map)['vibes'] as Map;
      final user = _user()
        ..lookList = [
          {'id': 1, 'name': 'Supper club brand', 'theme': Map<String, dynamic>.from(vibes['bankers-classic'] as Map), 'default': true},
          {'id': 2, 'name': 'Summer', 'theme': Map<String, dynamic>.from(vibes['bubblegum-pop'] as Map), 'default': false},
        ];
      final p = await _problems(tester, d, _eventPage(owner: true, user: user), act: () async {
        await tester.tap(find.byTooltip('Make it yours').first, warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        // The edit hint's snack bar sits over the panel at a large text size;
        // the host waits it out, and so does the test.
        await tester.pump(const Duration(seconds: 6));
        await tester.pump(const Duration(seconds: 1));
        // THEME (Sep 29 2026): the looks stand on the Design side itself.
        await tester.tap(find.byKey(const ValueKey('panel-side-design')), warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
      await _reach(tester, find.text('Your looks'), 'Theme drew the saved group');
      expect(find.text('App theme'), findsNothing);
      expect(find.text('PRESETS'), findsNothing, reason: 'house headings, never small grey caps');
      expect(find.text('Colours, fonts and artwork'), findsOneWidget, reason: "the rest of the theme is one row under the looks");
      expect(find.text('Supper club brand'), findsOneWidget);
      expect(find.text('New events'), findsOneWidget);
      expect(user.lookCalls, contains('list_looks'));
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'look_page', d, wide: true);

      final svc = _lastEventSvc!;
      await _tap(tester, 'Summer');
      expect(svc.appliedLooks, ['2:make_it_yours']);

      await _tap(tester, 'Save this look');
      await _tap(tester, 'Save');
      expect(user.lookCalls, contains('save_look:My look:make_it_yours'));
      expect(user.lastSavedTheme, svc.ast!['theme']);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(seconds: 1));
      FunnelClient.instance.detach();
    });

    // A NEW EVENT'S FIRST OPEN: Make it yours opens by itself – on a device as
    // a BAR (the event showing), which opens the panel; on a wide window in
    // the desk's column. "What Mimi read" is on its first screen.
    //
    // THE CAP IS ASSERTED, NOT TRUSTED: at ordinary text the page must still
    // be visible behind the device panel; at large text it may take the
    // screen, but it must FIT it (a Positioned with no `top` runs off the top
    // of a Stack in silence – the first cut of the dock did, 878px on 844).
    testWidgets('event page · make it yours · first open · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: true, isNewBuild: true));
      await _reach(tester, find.byType(MakeItYoursPanel), 'Make it yours opened by itself');
      final docked = tester.widget<MakeItYoursPanel>(find.byType(MakeItYoursPanel)).docked;
      if (!docked) {
        // The bar first: the event is what shows.
        expect(find.byKey(const ValueKey('panel-sides')), findsNothing, reason: 'it opens folded to its bar');
        expect(tester.getSize(find.byType(MakeItYoursPanel)).height, lessThan(d.size.height * 0.4),
            reason: 'the bar leaves the event showing');
        await _look(tester, 'event_page_make_it_yours_bar', d);
        // The whole bar opens it (at 3.1x there is no Open button).
        await tester.tap(find.text('Make it yours'), warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.text('What Mimi read'), findsOneWidget, reason: 'the first open reads the sentence back');
      expect(find.byKey(const ValueKey('panel-sides')), findsOneWidget, reason: 'the first screen drew');
      final panel = tester.getSize(find.byType(MakeItYoursPanel));
      if (docked) {
        // The desk's column: its full height, beside the whole event.
        expect(panel.height, greaterThan(d.size.height * 0.6), reason: 'the column holds it');
      } else if (d.textScale < 1.6) {
        expect(panel.height, lessThan(d.size.height * 0.78),
            reason: 'the panel left ${(d.size.height - panel.height).round()}px of the page showing');
      } else {
        expect(panel.height, lessThanOrEqualTo(d.size.height),
            reason: 'the panel ran ${(panel.height - d.size.height).round()}px off the screen');
      }
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'event_page_make_it_yours_first', d);
      await tester.pump(const Duration(seconds: 7)); // the onboarding highlight timer
      FunnelClient.instance.detach();
    });

    // UX-AUDIT H2/M10: a host's FIRST event opens straight into Make it yours.
    // The first-event sheet ("Your event is live. Evolve to edit…", "add a
    // dark mode toggle") is retired – it was software words in front of a
    // page the host had not seen yet.
    testWidgets('event page · first event ever · ${d.name}', (tester) async {
      final user = _user()
        ..profile = UserProfile(id: 1, email: 'priya@example.com', username: 'priya', signatureName: 'Priya', seenFirstBuildHint: false);
      final p = await _problems(tester, d, _eventPage(owner: true, user: user));
      await _reach(tester, find.byType(MakeItYoursPanel), 'Make it yours opened on a first event');
      expect(find.textContaining('Your event is live'), findsNothing);
      expect(find.textContaining('dark mode'), findsNothing);
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'event_page_first_event', d);
      await tester.pump(const Duration(seconds: 7));
      FunnelClient.instance.detach();
    });
    testWidgets('event page · guest naming · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: false, setUp: (svc) {
        svc.role = 'visitor';
        svc.callerName = null;
      }));
      await _reach(tester, find.text('Just looking'), 'the naming dialog opened');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      await _look(tester, 'event_page_guest_naming', d);
      FunnelClient.instance.detach();
    });

    for (final (name, setUp, shows) in <(String, void Function(_EventSvc), String)>[
      ('called off', (svc) => svc.cancelled = true, 'This event is called off'),
      ('reconnecting', (svc) => svc.reconnecting = true, 'Reconnecting…'),
    ]) {
      testWidgets('event page · $name · ${d.name}', (tester) async {
        final p = await _problems(tester, d, _eventPage(owner: true, setUp: setUp));
        await _reach(tester, find.textContaining(shows), 'the $name state drew');
        expect(p, isEmpty, reason: '\n${p.join('\n')}');
        await _look(tester, 'event_page_${name.replaceAll(' ', '_')}', d);
        await tester.pump(const Duration(seconds: 7)); // the changes timer
        FunnelClient.instance.detach();
      });
    }

    // THE NOTE (owner, Sep 30 2026): an edit's "what changed" floats nothing
    // over the page any more – the Ask box's reply says it, in the builder's
    // own words.
    testWidgets('event page · an edit floats no change pills · ${d.name}', (tester) async {
      final p = await _problems(
        tester,
        d,
        _eventPage(
          owner: true,
          setUp: (svc) => svc.changes = {'added': ['A bring list for the courses'], 'changed': [], 'removed': []},
        ),
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.textContaining('what changed'), findsNothing);
      expect(find.text('A bring list for the courses'), findsNothing);
      await tester.pump(const Duration(seconds: 7));
      FunnelClient.instance.detach();
    });

    // AI-DOOR-PLAN (owner, Sep 22 2026): an unsaved draft puts NOTHING over
    // the page – "its not a snackbar its literally a request for input". The
    // desk's first row ("Your edits aren't live yet · Look") asks instead.
    testWidgets('event page · unsaved draft floats nothing over the page · ${d.name}', (tester) async {
      final p = await _problems(tester, d, _eventPage(owner: true, setUp: (svc) => svc.draft = true));
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.textContaining('Unsaved changes'), findsNothing);
      expect(find.text('Resume'), findsNothing);
      FunnelClient.instance.detach();
    });
  }

  // RENDER-PLAN part 4: every template inside the real event chrome, in the
  // look the server gives it, as a guest and as the owner, on every device.
  group('every template in the event page', () {
    for (final slug in _templateSlugs()) {
      testWidgets('$slug in the event page on every device', (tester) async {
        final problems = <String>[];
        for (final d in _devices) {
          for (final owner in const [false, true]) {
            final p = await _problems(tester, d, _eventPage(slug: slug, owner: owner));
            for (final m in p) {
              problems.add('[$slug · ${d.name} · ${owner ? 'owner' : 'guest'}] $m');
            }
            if (find.byType(AstRenderer).evaluate().isEmpty) {
              problems.add('[$slug · ${d.name} · ${owner ? 'owner' : 'guest'}] the page did not draw');
            }
          }
        }
        FunnelClient.instance.detach();
        expect(problems, isEmpty, reason: '\n${problems.join('\n')}');
      });
    }
  });

  // THE EVENT'S NAME in the wide top row (owner, Sep 27 2026), guests too, in
  // the event's heading face.
  for (final owner in const [false, true]) {
    testWidgets("the wide top row says the event's name · ${owner ? 'owner' : 'guest'}", (tester) async {
      const d = _Device('web-wide', Size(1280, 900), 1.0);
      final p = await _problems(tester, d, _eventPage(owner: owner));
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      final title = _lastEventSvc!.appTitle!;
      expect(title, isNotEmpty);
      expect(find.descendant(of: find.byType(AppBar), matching: find.text(title)), findsOneWidget);
      FunnelClient.instance.detach();
    });
  }

  // CREATE-PLAN §15 (owner, Sep 15): a "When" chip that names a shape and
  // never asks for the day reads as a gap. These TAP the chips — the matrix
  // above only ever draws the sheet as it opens — on the narrowest device, so
  // the follow-up is proved to appear AND to fit.
  //
  // THE GALLERY LANE'S CHIPS since Sep 26 2026: the sentence sheet has none
  // (the when goes in the sentence – MAKE-IT-YOURS-PLAN §5). An occasion that
  // declares no time of its own offers the same chips, with the same rule.
  group("the create sheet's When asks for the value", () {
    const d = _Device('small-phone', Size(320, 640), 1.0);

    Future<List<String>> openSheet(WidgetTester tester, {required String chip}) =>
        _problems(
          tester,
          d,
          _opener((ctx) => showDialog<void>(
                context: ctx,
                builder: (_) => CreateAppDialog(
                  svc: _user(),
                  onUseTemplate: (_) {},
                  detailsFor: AppTemplate(
                    slug: 'supper-club',
                    title: 'Supper club',
                    icon: '🍽️',
                    description: 'A long enough description of what this occasion sets up for the host and guests.',
                  ),
                ),
              )),
          act: () async {
            await _tap(tester, 'open');
            await _tap(tester, chip);
          },
        );

    testWidgets('One day opens the date picker, and the chip then says the day', (tester) async {
      final p = await openSheet(tester, chip: 'One day');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');

      // The picker is the follow-up: it opens on the tap, unasked.
      expect(find.byType(DatePickerDialog), findsOneWidget,
          reason: 'picking "One day" must ask which day');

      // Take the day it offers; the chip must then read it back, so the
      // answer is visible without opening anything.
      await _tap(tester, 'OK');
      await tester.pumpAndSettle();
      final day = DateTime.now().add(const Duration(days: 7));
      expect(find.text('Date · ${day.month}/${day.day}/${day.year}'), findsWidgets,
          reason: 'the chip must show the day that was picked');

      await _look(tester, 'create_when_day_picked', d);
      FunnelClient.instance.detach();
    });

    testWidgets('Repeats asks for the rhythm', (tester) async {
      final p = await openSheet(tester, chip: 'Repeats');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.byType(CadencePicker), findsOneWidget,
          reason: 'picking "Repeats" must ask how often');
      expect(find.byType(DatePickerDialog), findsNothing,
          reason: 'a repeat has a rhythm, not a day');
      FunnelClient.instance.detach();
    });

    // "A goal asks for nothing – its target is in the sentence" WAS HERE, and
    // it is the clearest statement of why the shape went (UX-AUDIT-9, Sep 20
    // 2026): the one chip on the create sheet that asked the host for no
    // moment at all. Every remaining chip asks for a day or a rhythm, and the
    // two tests above cover both — so there is nothing left to re-home here.
    testWidgets('every chip the sheet offers asks for its own value', (tester) async {
      // The chips are the whole time-shape vocabulary, so a shape added or
      // removed without a value to ask for fails here rather than shipping a
      // step that looks broken.
      for (final chip in const ['One day', 'Several days', 'Repeats']) {
        final p = await openSheet(tester, chip: chip);
        expect(p, isEmpty, reason: '$chip\n${p.join('\n')}');
      }
      FunnelClient.instance.detach();
    });
  });
}
