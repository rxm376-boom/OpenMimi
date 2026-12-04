// ROUND-DAY-PLAN §1 — "Call off one of them", the static door.
//
// The host sees the words guests will get before the tap, can change them,
// and the tap sends exactly what is on the screen. A round already past sends
// nobody anything, and the page says so instead of showing a message box.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/round_off_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc(this.when) : super(socketClient: SocketClient.guest('round-off'), buildId: 1);

  final String when;
  final sent = <Map<String, String?>>[];

  @override
  Future<Object> roundOffPreview({String? date, String? note}) async => {
        'day': date ?? '2026-10-01',
        'when': when,
        'text': when == 'ahead'
            ? 'Karaoke Night is off on Thu, Oct 1.${(note ?? '').isEmpty ? '' : ' $note.'} The next one is Thu, Oct 8.'
            : null,
      };

  @override
  Future<String?> callOffRound({String? date, String? note, String? text, String? door}) async {
    sent.add({'date': date, 'note': note, 'text': text, 'door': door});
    return null;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

// Opened the way Event details opens it – through the event panel – so the
// page is drawn in its real frame (the settings test's own opener).
Future<void> _open(WidgetTester tester, _Svc svc) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: TextButton(onPressed: () => showRoundOffSheet(ctx, svc), child: const Text('open')),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.tap(find.text('open'));
  await _settle(tester);
}

// RENDER AND LOOK: the page as a PNG, for the person verifying it. Only when
// ROUND_OFF_SHOTS names a folder, so an ordinary run writes nothing.
Future<void> _shot(WidgetTester tester, String name) async {
  final dir = Platform.environment['ROUND_OFF_SHOTS'];
  if (dir == null) return;
  RenderObject? node = tester.renderObject(find.byType(RoundOffPage));
  while (node != null && node is! RenderRepaintBoundary) {
    node = node.parent;
  }
  if (node is! RenderRepaintBoundary) return;
  final boundary = node;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
    // THE PANEL'S FACE. The event panel draws in the event's heading face
    // through google_fonts, which cannot fetch in a test and fails the first
    // test that asks. So the panel is handed a family google_fonts does not
    // know (it gives up synchronously and keeps the style) that IS registered
    // here with a real face – real glyph widths, no fetch.
    final root = Platform.environment['FLUTTER_ROOT'] ?? '';
    final face = FontLoader('RoundOffTestFace');
    for (final f in const ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
      face.addFont(Future.value(ByteData.sublistView(File('$root/bin/cache/artifacts/material_fonts/$f').readAsBytesSync())));
    }
    await face.load();
    EventPanel.ambientTokens = DesignTokens.fromThemeBlock({'font': 'RoundOffTestFace'}, Brightness.light);
  });

  testWidgets('shows the words guests get, and sends exactly what is on the screen', (tester) async {
    final svc = _Svc('ahead');
    await _open(tester, svc);
    await _shot(tester, 'round_off_ahead');

    expect(find.text('Which one'), findsOneWidget);
    expect(find.text('What everyone gets'), findsOneWidget);
    expect(find.text('Thu, Oct 1'), findsOneWidget);
    expect(find.textContaining('Karaoke Night is off on Thu, Oct 1.'), findsOneWidget);

    // The host rewrites the message; their words are what goes.
    await tester.enterText(find.byType(TextField).last, 'No karaoke this Thursday – sorry, all!');
    await tester.tap(find.text('Call it off and tell everyone'));
    await _settle(tester);

    expect(svc.sent.single['text'], 'No karaoke this Thursday – sorry, all!');
    expect(svc.sent.single['date'], '2026-10-01');
  });

  testWidgets('a round already past is marked off and nobody is sent anything', (tester) async {
    final svc = _Svc('after');
    await _open(tester, svc);
    await _shot(tester, 'round_off_after');

    expect(find.textContaining('that day has been and gone'), findsOneWidget);
    await tester.tap(find.text('Mark it as called off'));
    await _settle(tester);
    expect(svc.sent.single['text'], isNull);
  });
}
