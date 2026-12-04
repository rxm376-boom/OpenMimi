// REQUESTS GO ON THE DESK (walk, Journey 67): somebody asking to join is a
// Needs-you row on the event's own desk, answered there – Let them in / Not
// this time – not only an Alert on home.
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _FakeSvc extends BuildChannelService {
  _FakeSvc() : super(socketClient: SocketClient.guest('join-requests'), buildId: 1) {
    isOwner = true;
  }

  final List<(int, bool)> answered = [];

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<String?> joinRequestAnswer(int requesterId, bool approve) async {
    answered.add((requesterId, approve));
    return null;
  }
}

// The row as the server sends it (EventBrief's `proposal_action` for
// `kind: :join_request`).
Map<String, dynamic> _desk() => {
  'phase': 'closing_in',
  'subtitle': 'Fri 23 Oct',
  'headline': '1 thing to sort',
  'section': 'Still needs doing',
  'rows': [
    {
      'id': 'join:41',
      'family': 'join',
      'severity': 'attention',
      'icon': 'users',
      'title': 'Avery Stone asked to join',
      'detail': "They can't see the event until you let them in.",
      'label': 'Decide',
      'urgent': true,
      'primary': true,
      'action': {
        'kind': 'join_request',
        'requester_id': 41,
        'options': [
          {'value': 'approve', 'label': 'Let them in'},
          {'value': 'decline', 'label': 'Not this time'},
        ],
      },
    },
  ],
  'concerns': [],
  'manager': {
    'act': {'on': false},
    'shape': {'on': false},
    'log': [],
  },
  'running': [],
  'areas': [],
  'watched': [],
  'ran': [],
};

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('the row names who is asking and answers from the desk', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _FakeSvc()..desk = _desk();
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(
        body: SafeArea(
          child: HostDeskPanel(
            svc: svc,
            tokens: DesignTokens.fallback(Brightness.light),
            onIntent: (_) async {},
            onWatch: (p, c) async => null,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Avery Stone asked to join'), findsOneWidget);
    // Its two answers, and no generic button beside them.
    expect(find.text('Decide'), findsNothing);

    await tester.tap(find.text('Not this time'));
    await tester.pumpAndSettle();
    expect(find.text("Okay – they won't be let in."), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    await tester.tap(find.text('Let them in'));
    await tester.pumpAndSettle();
    expect(svc.answered, [(41, false), (41, true)]);
    expect(find.text("They're in – they've been told."), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
  });
}
