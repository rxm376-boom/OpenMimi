// Owner, Sep 25 2026 – three rulings, each beside the case it must leave alone:
//
//   * a guest's column beside a wide event opens by itself only when there is
//     something in it, and folded, the event keeps its width in the middle;
//   * everyone the event lets in reads the chat, but only someone signed in
//     writes;
//   * every drawing a host asks for is kept, up to five, and the host removes
//     one to make room.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/artwork_section.dart';
import 'package:autogenesis_frontend/widgets/centered_content.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:autogenesis_frontend/widgets/guest_column_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Svc extends BuildChannelService {
  _Svc({this.options = const [], this.drawn = 0})
      : super(socketClient: SocketClient.guest('sep25'), buildId: 1);

  final List<Map<String, dynamic>> options;
  final int drawn;
  final dismissed = <String>[];

  @override
  String? get memberKey => '7';

  @override
  List<Map<String, dynamic>> get chatMessages => const [
        {'id': 1, 'body': 'Bring a dish!', 'sender_key': '9', 'user_id': 9},
      ];

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async => {'hasMore': false};

  @override
  Map<String, dynamic>? get motif => {'id': 'on-now', 'hero': null};

  @override
  Future<List<Map<String, dynamic>>> listMotifOptions() async => options;

  @override
  int get motifDrawn => drawn;

  @override
  int get motifDrawnMax => 5;

  @override
  bool get motifStripFull => drawn >= 5;

  @override
  Future<String?> dismissMotif(String id) async {
    dismissed.add(id);
    return null;
  }
}

DesignTokens get _t => DesignTokens.fallback(Brightness.light);

Future<void> _pump(WidgetTester tester, Widget child, {Size size = const Size(900, 1200)}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group("the guest's column", () {
    test('opens by itself only when there is something in it; their own choice wins', () {
      expect(guestColumnStartsOpen(hasAlerts: false, hasMessages: false), isFalse);
      expect(guestColumnStartsOpen(hasAlerts: false, hasMessages: true), isTrue);
      expect(guestColumnStartsOpen(hasAlerts: true, hasMessages: false), isTrue);
      expect(guestColumnStartsOpen(saved: 'folded', hasAlerts: true, hasMessages: true), isFalse);
      expect(guestColumnStartsOpen(saved: 'open', hasAlerts: false, hasMessages: false), isTrue);
    });

    Widget frame({required bool open}) => SizedBox(
          width: kChromeInnerWidth,
          height: 800,
          child: GuestColumnFrame(
            open: open,
            animate: false,
            main: const ColoredBox(key: ValueKey('event'), color: Colors.white),
            side: const ColoredBox(key: ValueKey('column'), color: Colors.grey),
          ),
        );

    testWidgets('folded, the event keeps its width in the middle and the column is not built', (tester) async {
      await _pump(tester, Center(child: frame(open: false)), size: const Size(1400, 900));

      final event = tester.getRect(find.byKey(const ValueKey('event')));
      final frameRect = tester.getRect(find.byType(GuestColumnFrame));
      expect(event.width, kFrameMainWidth, reason: 'the event changed width when the column went away');
      expect(event.center.dx, closeTo(frameRect.center.dx, 0.5), reason: 'not in the middle');
      expect(find.byKey(const ValueKey('column')), findsNothing);
    });

    testWidgets('open, it is the desktop split: the event on the left, the column beside it', (tester) async {
      await _pump(tester, Center(child: frame(open: true)), size: const Size(1400, 900));

      final event = tester.getRect(find.byKey(const ValueKey('event')));
      final column = tester.getRect(find.byKey(const ValueKey('column')));
      final frameRect = tester.getRect(find.byType(GuestColumnFrame));
      expect(event.left, frameRect.left);
      expect(event.width, kFrameMainWidth);
      expect(column.left, closeTo(event.right + kFrameGap, 0.5));
      expect(column.width, kFrameSideWidth);
    });

    testWidgets('folding slides the column out, then takes it away', (tester) async {
      var open = true;
      late StateSetter set;
      await _pump(
        tester,
        Center(
          child: StatefulBuilder(builder: (context, s) {
            set = s;
            return SizedBox(
              width: kChromeInnerWidth,
              height: 800,
              child: GuestColumnFrame(
                open: open,
                leaving: !open,
                main: const SizedBox.expand(),
                side: const ColoredBox(key: ValueKey('column'), color: Colors.grey),
              ),
            );
          }),
        ),
        size: const Size(1400, 900),
      );
      set(() => open = false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('column')), findsOneWidget, reason: 'it should slide, not vanish');
      await tester.pumpAndSettle();
    });
  });

  group('writing in the chat takes an account', () {
    testWidgets('signed out: they read, and "Sign in to write" stands where the box would be', (tester) async {
      var asked = 0;
      await _pump(
        tester,
        CommunityChatPanel(
          channel: _Svc(),
          tokens: _t,
          currentUserId: -1,
          onClose: () {},
          chromeless: true,
          onSignIn: () => asked++,
        ),
      );

      expect(find.text('Bring a dish!'), findsOneWidget, reason: 'a signed-out guest must still read');
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-sign-in')));
      await tester.pumpAndSettle();
      expect(asked, 1);
    });

    testWidgets('signed out with no way in offered: it says so, and still no box', (tester) async {
      await _pump(
        tester,
        CommunityChatPanel(channel: _Svc(), tokens: _t, currentUserId: -1, onClose: () {}, chromeless: true),
      );
      expect(find.text('Sign in to write in the chat.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('signed in: the box, and no sign-in', (tester) async {
      await _pump(
        tester,
        CommunityChatPanel(channel: _Svc(), tokens: _t, currentUserId: 7, onClose: () {}, chromeless: true, onSignIn: () {}),
      );
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-sign-in')), findsNothing);
    });
  });

  group("the host's five drawings", () {
    final strip = [
      {'id': 'mine-1', 'drawn': true, 'live': false},
      {'id': 'live-one', 'drawn': true, 'live': true},
      {'id': 'bank-1', 'drawn': false, 'live': false},
    ];

    Widget section(_Svc svc) => SingleChildScrollView(
          child: ArtworkSection(svc: svc, tokens: _t, offerNewArtwork: true),
        );

    testWidgets('a saved drawing can be removed, after asking; the live one and the library cannot', (tester) async {
      final svc = _Svc(options: strip, drawn: 3);
      await _pump(tester, section(svc));

      expect(find.byTooltip('Remove this drawing'), findsOneWidget, reason: 'only the saved drawing that is not live');
      expect(find.text('Live now'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove this drawing'));
      await tester.pumpAndSettle();
      expect(find.text('Remove this drawing?'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(svc.dismissed, ['mine-1']);
    });

    testWidgets('room left: the count, and Make new artwork works', (tester) async {
      await _pump(tester, section(_Svc(options: strip, drawn: 3)));
      expect(find.textContaining('3 of 5 drawings saved'), findsOneWidget);
      final button = tester.widget<ButtonStyleButton>(
        find.ancestor(of: find.text('Make new artwork'), matching: find.bySubtype<ButtonStyleButton>()),
      );
      expect(button.onPressed, isNotNull);
    });

    testWidgets('a full strip asks for room instead of dropping one', (tester) async {
      await _pump(tester, section(_Svc(options: strip, drawn: 5)));
      expect(find.textContaining('remove one to make a new drawing'), findsOneWidget);
      final button = tester.widget<ButtonStyleButton>(
        find.ancestor(of: find.text('Make new artwork'), matching: find.bySubtype<ButtonStyleButton>()),
      );
      expect(button.onPressed, isNull);
    });
  });
}
