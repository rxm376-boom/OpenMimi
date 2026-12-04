// THE REJOIN CODE HAS TO BE READABLE WHERE IT IS SHOWN.
//
// A link guest who leaves no email gets one way back to their name and
// answers on another device: the code on "One thing to keep", which they are
// told to screenshot or jot down. The walk of Sep 22 opened it at device
// width (375) and the 16-letter code ran out of its box, with the copy icon
// drawn over its last letter – the one screen where every letter matters.
//
// Real fonts, because the test font's glyph widths are not the page's and
// an overflow test in the test font says nothing (see support/real_fonts).

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/onboarding_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';

const _code = 'LKNC3DRWYLISJJ2F';

// As the box shows it since Journey 14: a fixed-width face in groups of four
// (the copy is still the bare code).
const _shown = 'LKNC 3DRW YLIS JJ2F';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('rejoin-code'), buildId: 1);

  @override
  Future<String?> setParticipant(
    String name, {
    String? email,
    String? phone,
    bool anyway = false,
  }) async {
    lastRejoinCodeEmailed = false;
    lastParticipantClaimable = null;
    return _code;
  }
}

Future<void> _openCode(WidgetTester tester, {double textScale = 1}) async {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final svc = _Svc();
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => OnboardingDialog.show(context, svc),
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, 'Ann');
  await tester.tap(find.text("I'm in"));
  await tester.pumpAndSettle();
  expect(find.text('One thing to keep'), findsOneWidget);
}

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final scale in [1.0, 1.5]) {
    testWidgets('the whole code sits inside its box, clear of the copy icon '
        '(text ×$scale)', (tester) async {
      await _openCode(tester, textScale: scale);

      expect(tester.takeException(), isNull);
      final code = tester.getRect(find.text(_shown));
      final icon = tester.getRect(find.byIcon(Icons.copy));
      final box = tester.getRect(find.ancestor(
        of: find.text(_shown),
        matching: find.byType(Container),
      ).first);

      expect(code.right, lessThanOrEqualTo(icon.left),
          reason: 'the copy icon is drawn over the code');
      expect(icon.right, lessThanOrEqualTo(box.right),
          reason: 'the copy icon hangs out of the code box');
      expect(code.left, greaterThanOrEqualTo(box.left));
    });
  }
}
