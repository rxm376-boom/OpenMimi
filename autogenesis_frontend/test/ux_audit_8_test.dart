// UX-AUDIT-8, the app's half.
//
//   * M2: a failure is still a MOMENT and never a rail row — it just waits
//     for an open the host is actually present for, and their sentence
//     survives it.
//   * L2: the RSVP card says you already have something on that day.
//   * M3: the Spots field says which spots it means.
//   * L3: the last of the old product's vocabulary is off the surfaces a
//     host meets daily.
//
// Real fonts and a device's width, so a row that cannot hold its words fails
// here rather than on somebody's device.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';

import 'support/real_fonts.dart';

/// A rail row as the SERIALIZER sends it. `status` is load-bearing: `failed`
/// falls back to "rawCode is bad_code" when it is absent and `isGenerating` to
/// "rawCode is empty", so a fixture that omits it is an IN-FLIGHT row and the
/// assertions below would pass for the wrong reason.
Build buildRow(int id, {String? title, String? prompt, required String status, bool retryable = false}) {
  return Build.fromJson({
    'id': id,
    'title': title,
    'prompt': prompt,
    'role': 'owner',
    'status': status,
    'retryable': retryable,
  });
}

void main() {
  setUpAll(loadRealFonts);

  // ── M2 ────────────────────────────────────────────────────────
  //
  // THE RULING THIS MUST NOT BREAK, from `home_screen.dart`: "BUILD FAILURES
  // are a moment, not a state (events pivot): the rail doesn't render failed
  // builds." The fix defers WHEN the moment fires; it must never turn the
  // failure into something that sits there. This group is the guard on that,
  // and it is the first thing in the file for that reason.

  group('M2 · a failure is still a moment, never a row', () {
    testWidgets('the rail renders nothing for a failed build', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EventRail(
              builds: [buildRow(1, prompt: 'taco night for twelve', status: 'failed', retryable: true)],
              onOpen: (_) {},
              onCreate: () {},
              showCreate: false,
            ),
          ),
        ),
      );
      await tester.pump();

      // Not the sentence, not a retry, not a remove - nothing.
      expect(find.textContaining('taco night'), findsNothing);
      expect(find.text('Try again'), findsNothing);
    });

    // THE PAIR: the rail is unchanged for everything else, so a pass above
    // cannot mean the rail simply drew nothing at all.
    testWidgets('and still renders one that is building', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EventRail(
              builds: [buildRow(2, prompt: 'taco night for twelve', status: 'generating')],
              onOpen: (_) {},
              onCreate: () {},
              showCreate: false,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('taco night'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    // THEIR WORDS SURVIVE, which is the half that stings. The build is still
    // deleted and still never on the rail; the sentence comes back in the box
    // they would otherwise be retyping it into.
    //
    // Checked at the SOURCE rather than pumped: the create screen runs a clock
    // of its own and fails the binding on teardown for reasons unrelated to
    // this, and the wiring is what matters - three links, end to end.
    test('the sentence that failed is carried to the create box', () {
      final home = File('lib/ui/home_screen.dart').readAsStringSync();
      final create = File('lib/ui/create_app_dialog.dart').readAsStringSync();

      // 1. the failure stashes the sentence...
      expect(home.contains("_lastFailedPrompt = prompt"), isTrue);
      // 2. ...create is handed it, once...
      expect(home.contains('initialPrompt: carried'), isTrue);
      expect(home.contains('_lastFailedPrompt = null'), isTrue);
      // 3. ...and it lands in the box.
      expect(create.contains('_ctrl.text = again'), isTrue);
    });

    // AND THE BUILD ITSELF IS STILL DELETED - the sentence outliving it is the
    // whole point, and a fix that kept the row instead would pass everything
    // above while breaking the ruling.
    test('the failed build is still pruned', () {
      final home = File('lib/ui/home_screen.dart').readAsStringSync();

      expect(home.contains('svc.deleteBuild(b.id)'), isTrue);
      expect(home.contains('_spokenFailures.contains'), isTrue);
    });
  });

  // ── L3: the last of the old product's vocabulary ─────────────────────────
  //
  // Read from the SOURCE rather than pumped, because these are six strings on
  // five different surfaces and pumping each one would test the harness more
  // than the copy. The house rule is "event", never "app" or "page", in
  // product voice — and "host", never "owner".

  group('L3 · the event is never called an app', () {
    String read(String path) => File(path).readAsStringSync();

    test('the edit-mode and generation copy says event', () {
      final src = read('lib/ui/miniapp_screen.dart');

      expect(src.contains("'Improving your app'"), isFalse);
      expect(src.contains("'Improving your app..."), isFalse);
      expect(src.contains('Tap any part of your app'), isFalse);

      // And says the right thing, so a pass cannot mean the line was deleted.
      expect(src.contains("'Improving your event'"), isTrue);
      expect(src.contains('Tap any part of your event'), isTrue);
    });

    test('the ask-to-join screen reads like its guest-side twin', () {
      final src = read('lib/ui/miniapp_screen.dart');

      expect(src.contains("You're not in this app yet"), isFalse);
      expect(src.contains('This app is invite-only'), isFalse);
      expect(src.contains('Ask the owner to let you in'), isFalse);

      expect(src.contains("You're not in this event yet"), isTrue);
      expect(src.contains('This event is invite-only'), isTrue);
      expect(src.contains('Ask the host to let you in'), isTrue);
    });
  });

  // ── L2: you already have something on ─────────────────────────────
  //
  // `Autogenesis.Availability` had exactly ONE consumer – the scheduling
  // instruments – while the RSVP card, where far more people commit to a day,
  // never asked the question. Wiring it up meant the DatePoll and the card
  // both deciding "is this viewer busy", which is two copies of one rule and
  // the drift every other finding in this round is about. So there is one
  // reader, and this is it: the poll and the card can only be right or wrong
  // together.

  group('L2 · the one reader behind the poll and the RSVP card', () {
    Map<String, dynamic> withCommitments(List<Map<String, dynamic>> rows) =>
        {r'$commitments': rows};

    // A DATED commitment matches its own day outright.
    test('a dated commitment collides with that exact day', () {
      final state = withCommitments([
        {'date': '2026-11-26', 'dow': 'thu', 'title': "Priya's birthday"},
      ]);

      expect(commitmentOn(state, DateTime(2026, 11, 26)), "Priya's birthday");
      expect(commitmentOn(state, DateTime(2026, 11, 27)), isNull);
    });

    // The server sends a dated commitment's weekday too, and a one-off
    // Thursday is not busy on EVERY Thursday. The walk of Sep 22 caught a
    // Saturday event telling its host "You said yes to Harry Potter Marathon
    // that day" five Saturdays early.
    test('a dated commitment does not collide on its weekday a week later', () {
      final state = withCommitments([
        {'date': '2026-11-26', 'dow': 'thu', 'title': "Priya's birthday"},
      ]);

      expect(commitmentOn(state, DateTime(2026, 12, 3)), isNull);
    });

    // A REPEATING one carries a weekday instead, and a standing Thursday
    // collides with a specific Thursday just as surely.
    test('a repeating commitment collides on its weekday', () {
      final state = withCommitments([
        {'date': null, 'dow': 'thu', 'title': 'Book club'},
      ]);

      // 2026-11-26 is a Thursday; the 27th is a Friday.
      expect(commitmentOn(state, DateTime(2026, 11, 26)), 'Book club');
      expect(commitmentOn(state, DateTime(2026, 11, 27)), isNull);
    });

    // THE PAIR FOR THE WHOLE GROUP: nothing on that day is silence, and so is
    // a viewer with no commitments at all. A reader that answered on an empty
    // diary would put a note on every RSVP card in the product.
    test('an empty diary is silence', () {
      expect(commitmentOn(const {}, DateTime(2026, 11, 26)), isNull);
      expect(commitmentOn(withCommitments(const []), DateTime(2026, 11, 26)), isNull);
    });

    // A commitment with no name cannot be said out loud – "You said yes to
    // that day" is not a sentence – so it reads as nothing rather than as an
    // empty quotation.
    test('a nameless commitment says nothing', () {
      final state = withCommitments([
        {'date': '2026-11-26', 'dow': 'thu', 'title': ''},
      ]);

      expect(commitmentOn(state, DateTime(2026, 11, 26)), isNull);
    });
  });

  // ── M3: which spots ──────────────────────────────────────────────────────

  group('M3 · the Spots field says what it counts', () {
    test('the capacity field carries its helper line', () {
      final src = File('lib/widgets/event_details_sheet.dart').readAsStringSync();

      // The field is still there, and now says which spots it means.
      expect(src.contains("labelText: 'Spots (capacity)'"), isTrue);
      expect(src.contains("Guests only"), isTrue);
      expect(src.contains("you aren't counted until you answer"), isTrue);
    });
  });
}
