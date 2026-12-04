import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import '../services/return_to.dart';
import 'auth_screen.dart';
import 'blank_event_form.dart';
import 'create_app_dialog.dart';
import '../widgets/house_palette.dart';

/// CREATE-PLAN §16 — DESCRIBE IT FIRST, SIGN IN ON BUILD (owner, Sep 21 2026).
///
/// Partiful opens its editor before anybody signs in; Luma puts a sign-in
/// window over its form. Mimi's version is one sentence: somebody who has not
/// signed in yet opens the same create sheet (signed-out mode, no account
/// channel), says what they are planning, and taps Build. Only then are they
/// asked to sign in — and the event is set up the moment they are in, without
/// being asked to build it a second time.
///
/// The hand-off is two small stores on the device, both half an hour, both
/// read once: [CreateDraft] keeps the sentence and the When chip, and
/// [CreateIntent] makes the first signed-in build open HOME (never the event
/// the guest came from), where the draft is built. Nothing is sent to the
/// server before sign-in, so there is nothing to abuse: an abandoned draft
/// expires on the device it was typed on.
///
/// Backing out of sign-in forgets both stores, the same rule "Make your own"
/// always had: a later sign-in from somewhere else is not this Build. It does
/// NOT forget the sentence: back returns to the sheet with it still typed
/// (and a single day or a repeat still picked), so a host who went back to
/// fix a word fixes the word (the walk, Sep 23 2026). Cancel on the sheet is
/// the way out.
///
/// [door] is where it was opened from, for the funnel only.
Future<void> startSignedOutCreate(BuildContext context, {required String door}) async {
  FunnelClient.instance.track('create_signed_out_opened', props: {'door': door});
  final nav = Navigator.of(context);

  String? typed;
  String? blankTitle;
  var blank = false;
  Map<String, dynamic>? picked;
  while (true) {
    var signInInstead = false;
    final request = blank ? null : await nav.push<CreateAppRequest>(
      MaterialPageRoute<CreateAppRequest>(
        fullscreenDialog: true,
        builder: (sheet) => HouseScope(child: CreateAppDialog(
          svc: null,
          onStartBlank: () {
            blank = true;
            nav.pop();
          },
          initialPrompt: typed,
          initialTimeShape: picked,
          onSignInInstead: () {
            signInInstead = true;
            Navigator.of(sheet).pop();
          },
        )),
      ),
    );
    if (!context.mounted) return;

    if (signInInstead) {
      await nav.push(
        MaterialPageRoute(
          builder: (_) => const AuthScreen(
            title: 'Welcome back',
            subtitle: 'New here? Signing in with any of these creates your account.',
          ),
        ),
      );
      return;
    }
    if (blank) {
      final title = await nav.push<String>(MaterialPageRoute(
        builder: (_) => HouseScope(child: BlankEventForm(
          initialTitle: blankTitle ?? '',
          onCreate: (title) async => nav.pop(title),
        )),
      ));
      if (!context.mounted) return;
      if (title == null) {
        blank = false;
        blankTitle = null;
        continue;
      }
      blankTitle = title;
    } else if (request == null) {
      return;
    }

    await CreateDraft.save(blank ? blankTitle! : request!.prompt, timeShape: request?.timeShape, blank: blank);
    await CreateIntent.set();
    FunnelClient.instance.track('create_signed_out_built', props: {
      'door': door,
      'time_shape': '${request?.timeShape?['lifecycle'] ?? 'none'}',
    });

    await nav.push(
      MaterialPageRoute(
        builder: (_) => AuthScreen(
          title: blank ? 'Sign in to create your event' : 'Sign in to build it',
          subtitle: 'Mimi sets up your event the moment you’re in.',
        ),
      ),
    );
    // Still on this screen means they did not sign in: a sign-in that completes
    // swaps the app's root and takes this context with it.
    if (!context.mounted) return;
    await CreateIntent.clear();
    await CreateDraft.clear();
    // Back to their sentence, still theirs.
    if (request != null) {
      typed = request.prompt;
      picked = request.timeShape;
    }
  }
}
