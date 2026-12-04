// PLAY-IT-THROUGH-PLAN – "HOW YOUR EVENT RUNS" FITS THE SCREEN IT IS OPENED ON.
//
// With REAL fonts (support/real_fonts.dart): the default test font draws every
// glyph as a full square, wraps every line more than any real face, and would
// make "it fits the owner's screen" a claim about a font nobody uses. The
// owner's own window was a 1080p laptop at 125% scaling – 1536×686 once the
// browser is taken off – and it is pinned here, because the first version of
// this layout was only ever tested on a kinder window and fell apart on theirs.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/device_notification.dart';
import 'package:autogenesis_frontend/widgets/play_it_through.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('fit'), buildId: 8);
}

String _iso(DateTime d) => d.toUtc().toIso8601String();

Map<String, dynamic> _line(String key, String lane, DateTime at, String title, String words, {String? changed}) => {
      'key': key,
      'job': lane == 'you' ? 'heads_up' : 'arc',
      'lane': lane,
      'state': 'planned',
      'title': title,
      'words': words,
      'audience': lane == 'you' ? 'you' : 'everyone coming',
      'by': lane == 'you' ? 'mimi' : 'countdown',
      'at': _iso(at),
      'label': 'Fri Nov 20, 10 AM',
      if (changed != null) 'changed': changed,
      'can': lane == 'you' ? <String>[] : ['stop', 'edit'],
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
      'from': _iso(DateTime.utc(2026, 11, 2)),
      'to': _iso(DateTime.utc(2026, 11, 24, 23, 59)),
      'now': _iso(DateTime.utc(2026, 11, 2, 15)),
      'layout': 'auto',
      'tabs': ['before', 'after'],
      'leads': {'before': 'asks people to answer', 'after': 'becomes the photos'},
      'phases': [
        {'phase': 'before', 'from': '2026-11-02', 'to': '2026-11-20', 'label': 'Mon Nov 2 – Fri Nov 20'},
        {'phase': 'after', 'from': '2026-11-21', 'to': '2026-11-24', 'label': 'Sat Nov 21 – Tue Nov 24'},
      ],
      'items': [
        _line('a', 'guests', DateTime.utc(2026, 11, 9, 10), 'Still coming?', 'Still thinking about Friendsgiving? Tap yes, no or maybe.'),
        _line('b', 'you', DateTime.utc(2026, 11, 11, 14), 'Your alert', '10 people have said yes to Friendsgiving.'),
        _line('d', 'guests', DateTime.utc(2026, 11, 20, 10), 'Friendsgiving is tomorrow', 'Friendsgiving is tomorrow!', changed: 'New words'),
        _line('e', 'guests', DateTime.utc(2026, 11, 22, 12), 'That\'s a wrap', 'Thanks for coming. Add your photos from last night.'),
      ],
      'gone': [],
      'if_only': [],
      'totals': {'guests': 3, 'you': 1, 'maybe': 2, 'phases': 2, 'memory_label': 'Sun Nov 22'},
      'calm': true,
      'asks': 0,
      'maybe_asks': 2,
    };

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  Future<Rect Function(Finder)> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: PlayItThroughView(
        svc: _Svc(),
        tokens: DesignTokens.fallback(Brightness.light),
        state: const <String, dynamic>{},
        initialRun: _run(),
      ),
    ));
    await tester.pump();
    FunnelClient.instance.detach();
    return tester.getRect;
  }

  for (final (name, size) in [
    ('the owner\'s window – a 1080p laptop at 125%', const Size(1536, 686)),
    ('a roomier laptop window', const Size(1440, 820)),
  ]) {
    testWidgets('$name: pages, the notification, Play, the line and the message\'s words are all on one screen', (tester) async {
      final rect = await pump(tester, size);
      expect(tester.takeException(), isNull);
      final screen = Offset.zero & size;
      bool inView(Finder f) => screen.contains(rect(f).topLeft) && screen.contains(rect(f).bottomRight);

      expect(inView(find.widgetWithText(FilledButton, 'Play')), isTrue, reason: 'Play');
      expect(inView(find.text('Nothing is waiting on you now.')), isTrue, reason: 'the reassurance');
      expect(inView(find.byType(DeviceNotification).first), isTrue, reason: 'the notification on the page');
      // Every section is titled (owner, Sep 22 2026).
      for (final title in ['Your page, phase by phase', 'Everything that goes out', 'This message']) {
        expect(inView(find.text(title)), isTrue, reason: title);
      }
      // The pages stand at full height on the left, not slivers…
      final page = rect(find.ancestor(of: find.byType(PhasePanel).first, matching: find.byType(AspectRatio)).first);
      expect(page.height, greaterThan(380));
      // …and the words of the message on the page are right beside it.
      // (The same words are on the page too, in its notification; the card's
      // copy is the one to the right of the pages.)
      final words = find.text('Friendsgiving is tomorrow!');
      final card = [for (final e in words.evaluate()) tester.getRect(find.byWidget(e.widget))].where((r) => r.left > page.right).toList();
      expect(card, hasLength(1), reason: 'the message\'s words, beside the pages');
      expect(screen.contains(card.single.topLeft) && screen.contains(card.single.bottomRight), isTrue, reason: 'the message\'s words, in view');
    });
  }
}
