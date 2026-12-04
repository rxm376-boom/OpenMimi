// GUEST GATES (owner, Sep 25 2026). Each door that asks a link guest for more
// opens the prompt that answers it, on the server's word:
//
//   the guestbook and reviews take an ACCOUNT  -> the sign-in the page owns
//   the question box takes a NAME              -> the name prompt
//   the date vote takes a NAME AND AN EMAIL    -> the name prompt, email required
//
// …and the name prompt's contact field is an email, never a phone: SMS is not
// built, so a phone number reached nobody.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/platform_intents.dart';
import 'package:autogenesis_frontend/widgets/onboarding_dialog.dart';

class _GuestSvc extends BuildChannelService {
  _GuestSvc({required this.code}) : super(socketClient: SocketClient.guest('gates'), buildId: 7);

  /// What every door answers.
  final String code;
  final participants = <Map<String, String?>>[];

  @override
  String? get appTitle => 'Taco Night';

  @override
  bool get needsOnboarding => true;

  @override
  Future<bool> guestbookSign(String collection, String text) async {
    lastRsvpErrorCode = code;
    return false;
  }

  @override
  Future<String?> reviewSubmit(String collection, int stars, String text) async {
    lastRsvpErrorCode = code;
    return 'Sign in to leave a review.';
  }

  @override
  Future<bool> qaSubmit(String collection, String question) async {
    lastRsvpErrorCode = code;
    return false;
  }

  @override
  Future<String?> datePollVote(String collection, String date, bool on) async {
    lastRsvpErrorCode = code;
    return 'Add your name first.';
  }

  @override
  Future<String?> setParticipant(String name, {String? email, String? phone, bool anyway = false}) async {
    participants.add({'name': name, 'email': email, 'phone': phone});
    return null;
  }
}

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })),
  ));
  return ctx;
}

void main() {
  testWidgets('the guestbook sends a link guest to sign in, saying what for', (tester) async {
    final ctx = await _host(tester);
    final asked = <String>[];
    await handlePlatformIntent(ctx, _GuestSvc(code: 'sign_in_required'), '__guestbook_sign__',
        {'collection': 'guestbook', 'text': 'Great night'}, onSignIn: (title, subtitle) => asked.add(title));
    await tester.pumpAndSettle();
    expect(asked, ['Sign the guestbook']);
    expect(find.byType(OnboardingDialog), findsNothing, reason: 'a name is no longer enough');
  });

  testWidgets('a review sends a link guest to sign in', (tester) async {
    final ctx = await _host(tester);
    final asked = <String>[];
    await handlePlatformIntent(ctx, _GuestSvc(code: 'sign_in_required'), '__review_submit__',
        {'collection': 'reviews', 'stars': 5, 'text': 'Loved it'}, onSignIn: (title, subtitle) => asked.add(title));
    await tester.pumpAndSettle();
    expect(asked, ['Leave a review']);
  });

  testWidgets('the question box asks a name, and no email', (tester) async {
    final ctx = await _host(tester);
    // Not awaited: it waits on the dialog this test reads.
    handlePlatformIntent(ctx, _GuestSvc(code: 'name_required'), '__qa_submit__', {'collection': 'questions', 'question': 'Parking?'});
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingDialog), findsOneWidget);
    expect(find.text('Email (optional)'), findsOneWidget);
  });

  testWidgets('the date vote asks a name and an email', (tester) async {
    final ctx = await _host(tester);
    handlePlatformIntent(ctx, _GuestSvc(code: 'name_required'), '__date_poll_vote__', {'collection': 'date_votes', 'date': '2031-10-03'});
    await tester.pumpAndSettle();
    expect(find.text('Vote on the date'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget, reason: 'the email is required, not optional');
  });

  testWidgets('the name prompt takes an email, never a phone', (tester) async {
    final ctx = await _host(tester);
    final svc = _GuestSvc(code: 'name_required');
    OnboardingDialog.show(ctx, svc, actionLabel: 'Send', skipLabel: 'Cancel');
    await tester.pumpAndSettle();

    expect(find.textContaining('phone'), findsNothing);
    await tester.enterText(find.byType(TextField).at(0), 'Ana');
    await tester.enterText(find.byType(TextField).at(1), '555 0100');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(find.text("That doesn't look like an email."), findsOneWidget);
    expect(svc.participants, isEmpty, reason: 'a phone number was saved');

    // Left empty, it is still optional.
    await tester.enterText(find.byType(TextField).at(1), '');
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(svc.participants.single['name'], 'Ana');
    expect(svc.participants.single['phone'], isNull);
  });
}
