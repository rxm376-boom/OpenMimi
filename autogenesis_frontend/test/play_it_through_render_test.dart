// RENDER-AND-LOOK harness for PLAY-IT-THROUGH-PLAN: draws "How your event
// runs" wide and on a device, with a real page in the panels. Skipped unless
//   RENDER=1 flutter test test/play_it_through_render_test.dart --update-goldens

import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/play_it_through.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

final _ast = <String, dynamic>{
  'ui': {
    'type': 'Page',
    'children': [
      {
        'type': 'Section',
        'nid': 's1',
        'title': 'Coming?',
        'children': [
          {'type': 'Countdown', 'to': '2026-11-21', 'label': 'until dinner'},
          {'type': 'Rsvp', 'title': 'Are you coming?'},
        ],
      },
      {
        'type': 'Section',
        'nid': 's2',
        'title': 'The bring list',
        'children': [
          {'type': 'Text', 'text': 'Turkey – Sam · Rolls – Priya · Pie – open'},
        ],
      },
      {
        'type': 'Section',
        'nid': 's3',
        'title': 'Photos',
        'children': [
          {'type': 'Text', 'text': 'Photos land here after the dinner.'},
        ],
      },
    ],
  },
};

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('run'), buildId: 7);

  @override
  Map<String, dynamic>? get build => {
        'title': 'Friendsgiving',
        'start_time': '16:00',
        'phase_views': {
          'before': {
            'section_weights': {'s1': 'lead', 's2': 'normal', 's3': 'folded'},
          },
          'after': {
            'section_weights': {'s1': 'folded', 's2': 'folded', 's3': 'lead'},
          },
        },
      };

  @override
  Map<String, dynamic>? get ast => _ast;
}

String _iso(DateTime d) => d.toUtc().toIso8601String();

Map<String, dynamic> _item(String key, String lane, DateTime at, String title, String words, {String? changed, List<String> can = const ['stop', 'edit']}) => {
      'key': key,
      'lane': lane,
      'state': 'planned',
      'title': title,
      'words': words,
      'audience': lane == 'you' ? 'you' : 'everyone coming',
      'by': lane == 'you' ? 'mimi' : 'countdown',
      'at': _iso(at),
      'label': '${['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][at.weekday - 1]} Nov ${at.day}, 10 AM',
      if (changed != null) 'changed': changed,
      'can': lane == 'you' ? <String>[] : can,
      'looks': {
        'push': {'title': 'Friendsgiving', 'body': words},
        'email': {'from': 'Mimi', 'subject': 'Friendsgiving: $words', 'preview': words},
      },
    };

Map<String, dynamic> _run() => {
      'available': true,
      'event_name': 'Friendsgiving',
      'made': '2026-11-02',
      'event_day': '2026-11-21',
      'from': _iso(DateTime(2026, 11, 2)),
      'to': _iso(DateTime(2026, 11, 24, 23, 59)),
      'now': _iso(DateTime(2026, 11, 3, 15)),
      'layout': 'auto',
      'tabs': ['before', 'after'],
      'leads': {'before': 'asks people to answer', 'after': 'becomes the photos'},
      'phases': [
        {'phase': 'before', 'from': '2026-11-02', 'to': '2026-11-20', 'label': 'Mon Nov 2 – Fri Nov 20'},
        {'phase': 'after', 'from': '2026-11-21', 'to': '2026-11-24', 'label': 'Sat Nov 21 – Tue Nov 24'},
      ],
      'items': [
        _item('a', 'guests', DateTime(2026, 11, 9, 10), 'A reminder to whoever hasn\'t answered', 'Still thinking about Friendsgiving? Tap yes, no or maybe.'),
        _item('b', 'you', DateTime(2026, 11, 11, 14), 'Your alert', '10 people have said yes to Friendsgiving.'),
        _item('c', 'guests', DateTime(2026, 11, 14, 10), 'One week to go', 'One week to Friendsgiving. The bring list is on the event.'),
        _item('d', 'guests', DateTime(2026, 11, 20, 18), 'Tomorrow', 'Tomorrow, 4 PM at 12 Maple St. You\'re bringing: rolls.', changed: 'Moved from Fri Nov 20, 9 AM to Fri Nov 20, 6 PM'),
        _item('e', 'guests', DateTime(2026, 11, 22, 12), 'That\'s a wrap', 'Thanks for coming. Add your photos from last night.'),
        {'key': 'p', 'lane': 'page', 'state': 'planned', 'title': 'The event switches to Memories', 'at': _iso(DateTime(2026, 11, 21))},
      ],
      'gone': [],
      'if_only': [
        {'job': 'waitlist', 'when': 'A seat opens', 'then': 'Mimi asks you before letting the next person in'},
      ],
      'totals': {'guests': 4, 'you': 1, 'maybe': 0, 'phases': 2, 'memory_label': 'Sun Nov 22'},
      'calm': true,
      'asks': 0,
    };

final _skip = Platform.environment['RENDER'] != '1';

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    if (!_skip) await loadRealFonts();
  });

  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: PlayItThroughView(
        svc: _Svc(),
        tokens: const DesignTokens(
          accent: Color(0xFFB8481F),
          mode: ThemeModeChoice.auto,
          font: FontPairing.geometric,
          density: Density.comfortable,
          radius: RadiusScale.soft,
          surfaceFamily: SurfaceFamily.slate,
          brightness: Brightness.light,
          customFont: 'HarnessFace',
        ),
        state: const <String, dynamic>{},
        initialRun: _run(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    FunnelClient.instance.detach();
  }

  testWidgets('wide', skip: _skip, (tester) async {
    await pump(tester, const Size(1536, 686));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/play_1_wide.png'));
  });

  testWidgets('device', skip: _skip, (tester) async {
    await pump(tester, const Size(390, 844));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/play_2_device.png'));
  });
}
