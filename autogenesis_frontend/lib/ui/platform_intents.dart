// Platform-backed component intents, shared by the guest screen and the
// member/owner screen (HOST-PLAN §1; the guest screen never routed these
// before, so a guest from the link could not vote on a DatePoll or join a
// Waitlist – every reserved intent fell through to dispatch_action and
// died on an unknown action id).
//
// The renderer fires reserved `__x__` intents for the platform-owned halves
// of Guestbook / Reviews / Waitlist / DatePoll / QABox / StickerWall /
// Rsvp; this maps each to its channel event on the service. Everything
// here is server-authorized – the client only carries the payload.

import 'dart:async' show unawaited;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../services/image_shrink.dart';
import '../services/user_channel_service.dart';
import '../services/tus_video_uploader.dart';
import '../services/video_byte_source.dart';
import '../services/video_compressor.dart';
import '../widgets/check_in_door.dart';
import '../widgets/host_thread_panel.dart';
import '../widgets/media_actions.dart';
import '../widgets/photo_pager.dart';
import '../widgets/video_upload_snack.dart';
import '../widgets/plan_move_prompt.dart';
import '../widgets/time_shape_flows.dart' show askToTellEveryone;
import '../services/open_external_url.dart';
import '../services/return_to.dart' show GuestbookDraft;
import '../snackbar_ext.dart';
import 'locked_in_line.dart';
import '../widgets/event_details_sheet.dart' show showEventDetailsSheet;
import '../widgets/onboarding_dialog.dart';
import '../widgets/past_rounds_sheet.dart';
import '../widgets/person_sheet.dart';

/// The reserved intents this handler owns (the guest screen consults it
/// before its name prompt so the prompt fires for the right taps).
const kPlatformIntents = {
  '__guestbook_sign__',
  '__sticker_remove__',
  // CRUD-PLAN §4D: the host list editor.
  '__host_list_op__',
  '__review_submit__',
  '__qa_submit__',
  '__report_guestbook__',
  '__report_review__',
  '__report_audio__',
  '__waitlist_join__',
  '__waitlist_leave__',
  // F86: a host lets one waiting person in (the desk's admission).
  '__waitlist_admit__',
  '__claim_assign__',
  '__pay_member__',
  '__date_poll_vote__',
  '__date_poll_lock__',
  '__slot_lock__',
  '__poll_lock__',
  // THE PLACE VOTE (Sep 25 2026): a platform primitive.
  '__place_vote_suggest__',
  '__place_vote_vote__',
  '__place_vote_remove__',
  '__place_vote_lock__',
  '__currently_add__',
  '__media_link_resolve__',
  '__rsvp_set__',
  '__rsvp_answer__',
  '__rsvp_set_for__',
  '__rsvp_answer_for__',
  '__rsvp_number_in_order__',
  '__rsvp_approve__',
  '__rsvp_close__',
  '__rsvp_open__',
  // Tap a name: the platform draws who somebody is, never the page.
  '__person_card__',
  // FACTS-HANDOFF §1: the platform's own leave-behind home.
  '__memory_add__',
  '__memory_remove__',
  '__memory_open__',
  '__memory_save_all__',
  // CHECK-IN: a guest's own code, off their RSVP.
  '__check_in_code__',
  // UX-AUDIT-2 H2: the viewer's own .ics, off their RSVP.
  '__add_to_calendar__',
  // UX-AUDIT-2 M5: the guest's private line to the hosts.
  '__host_thread__',
  // SETTINGS-PLAN §4: the RSVP's Chip in button – shown, and tapped through
  // to the host's own Venmo, Cash App or PayPal. The renderer opens the link
  // itself (nothing goes to the server but the funnel).
  '__chip_in__',
  // ROUNDS-PLAN §1/§2: the NextUp block's host affordances.
  '__next_up_edit__',
  '__epoch_rollover__',
  '__epoch_history__',
};

/// Handle a reserved platform intent. Returns true when `actionId` was one
/// (whether or not the server accepted it), false to let the caller route it
/// as an ordinary authored action.
/// A door that takes an ACCOUNT sends a link guest here: the screen that owns
/// the sign-in (the guest page) opens it, and ReturnTo brings them back to
/// the event. [title] and [subtitle] say what signing in is for.
typedef GateSignIn = void Function(String title, String subtitle);

/// GUEST GATES (owner, Sep 25 2026): the prompt a gate opened was answered and
/// the act went through.
void _gatePassed(BuildChannelService svc, String action, String need) => svc.trackEvents([
      {
        'event': 'guest_gate_passed',
        'props': {'action': action, 'need': need},
      },
    ]);

Future<bool> handlePlatformIntent(
  BuildContext context,
  BuildChannelService svc,
  String actionId,
  dynamic payload, {
  GateSignIn? onSignIn,
}) async {
  if (!kPlatformIntents.contains(actionId)) return false;
  final map = payload is Map ? Map<String, dynamic>.from(payload) : const <String, dynamic>{};

  void toast(String text, {bool error = false}) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(text), backgroundColor: error ? Colors.red : null),
    );
  }

  switch (actionId) {
    // ── SETTINGS-PLAN §4: chip-in, for the funnel only ───────────────────
    case '__chip_in__':
      svc.trackEvents([
        {
          'event': map['event'] == 'shown' ? 'chip_in_shown' : 'chip_in_tapped',
          'props': {
            if (map['provider'] != null) 'provider': '${map['provider']}',
            if (map['providers'] != null) 'providers': map['providers'],
            'required': map['required'] == true,
          },
        },
      ]);
      return true;

    // ── FACTS-HANDOFF §1: the platform's photo drop ──────────────────────
    case '__memory_add__':
      await _memoryAdd(context, svc, toast);
      return true;

    case '__memory_open__':
      final at = map['index'] is int ? map['index'] as int : int.tryParse('${map['index']}') ?? 0;
      await _memoryOpen(context, svc, at);
      return true;

    case '__memory_save_all__':
      final all = (svc.memories['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      await saveAllMedia(context, all, _dropHooks(svc));
      return true;

    case '__check_in_code__':
      await showCheckInCode(context, svc);
      return true;

    case '__host_thread__':
      if (context.mounted) await showHostThread(context, svc);
      return true;

    case '__add_to_calendar__':
      final url = '${map['url'] ?? ''}';
      if (url.isNotEmpty) await openExternalUrl(url);
      return true;

    case '__memory_remove__':
      final removeId = '${map['id'] ?? ''}';
      if (removeId.isEmpty) return true;
      final removeErr = await svc.memoryRemove(removeId);
      if (removeErr != null) toast(removeErr, error: true);
      return true;

    // ── RSVP (HOST-PLAN §1) ──────────────────────────────────────────────
    case '__rsvp_set__':
      await _rsvpSet(context, svc, map, toast);
      return true;

    // ASKS-PLAN §1: answering the host's questions on their own, without
    // touching whether they're coming.
    case '__rsvp_answer__':
      final answers = map['answers'] is Map ? Map<String, dynamic>.from(map['answers'] as Map) : null;
      if (answers == null || answers.isEmpty) return true;
      final err = await svc.rsvpAnswer(answers);
      toast(err ?? 'Thanks – saved.', error: err != null);
      return true;

    // WHO IS THIS? Tapping a name in a guest list. Everything shown is
    // decided server-side (the guest-list gate, roster membership, and
    // MemberProfile for every facet); this only names the person.
    case '__person_card__':
      final key = '${map['member_key'] ?? ''}';
      if (key.isEmpty) return true;
      // No "Message privately" on the card (MESSAGES-PLAN): only a guest
      // starts a private line with the hosts.
      if (context.mounted) {
        await showPersonSheet(context, svc.personCard, key);
      }
      return true;

    // P2P-PLAN §1: pay what this settlement says you owe. The row already
    // knows the payee and the amount; the server decides the payer and replies
    // with the ordinary pay_member effect, which _payMember already handles
    // (including "no payment method set up").
    case '__pay_member__':
      final member = '${map['member'] ?? ''}';
      if (member.isEmpty) return true;
      final err = await svc.payMemberIntent(
        member,
        amount: map['amount'] is num ? map['amount'] as num : null,
        memo: map['memo']?.toString(),
      );
      if (err != null) toast(err, error: true);
      return true;

    // SEAT-PLAN §2: the host seats somebody else. The name is resolved from
    // the roster server-side — the client only names the person.
    case '__claim_assign__':
      final item = '${map['item'] ?? ''}';
      if (item.isEmpty) return true;
      final err = await svc.claimAssign(
        item,
        memberKey: map['member_key']?.toString(),
        claimId: map['claim_id']?.toString(),
        list: map['list']?.toString(),
      );
      if (err != null) toast(err, error: true);
      return true;

    // A host answers one of the event's QUESTIONS for a guest. Distinct from
    // __rsvp_set_for__, which answers whether they're COMING.
    case '__rsvp_answer_for__':
      final forKey = map['member_key']?.toString() ?? '';
      final forAnswers = map['answers'] is Map
          ? Map<String, dynamic>.from(map['answers'] as Map)
          : const <String, dynamic>{};
      if (forKey.isEmpty || forAnswers.isEmpty) return true;
      final forErr = await svc.rsvpAnswerFor(forKey, forAnswers);
      toast(forErr ?? 'Saved their answer.', error: forErr != null);
      return true;

    // A host numbers everyone coming who has none yet (race numbers, tables).
    case '__rsvp_number_in_order__':
      final numberKey = map['key']?.toString() ?? '';
      if (numberKey.isEmpty) return true;
      final numberErr = await svc.rsvpNumberInOrder(numberKey);
      toast(numberErr ?? 'Numbered everyone – they can see theirs.', error: numberErr != null);
      return true;

    case '__rsvp_set_for__':
      final key = map['member_key']?.toString() ?? '';
      final status = map['status']?.toString() ?? '';
      if (key.isEmpty || status.isEmpty) return true;
      final err = await svc.rsvpSetFor(key, status, item: map['item']?.toString());
      toast(err ?? 'Saved their answer.', error: err != null);
      return true;

    // F86 (Journey 67): the waiting card's "Let them in" – the desk's own
    // admission held to this one person, so a guest going on other days gets
    // the day they waited for, and the line drops them.
    case '__waitlist_admit__':
      final admitKey = map['member_key']?.toString() ?? '';
      if (admitKey.isEmpty || !svc.isHost) return true;
      try {
        toast(await svc.managerAct('admit_next', {'key': admitKey}));
      } catch (e) {
        toast(e is String ? e : '$e', error: true);
      }
      return true;

    case '__rsvp_approve__':
      final key = map['member_key']?.toString() ?? '';
      final decision = map['decision']?.toString() ?? '';
      if (key.isEmpty || decision.isEmpty) return true;
      final err = await svc.rsvpApprove(key, decision);
      toast(err ?? (decision == 'approve' ? "They're in." : 'Okay – they won\'t be counted.'), error: err != null);
      return true;

    case '__rsvp_close__':
      final err = await svc.rsvpClose();
      toast(err ?? 'RSVPs are closed. You can still answer for someone.', error: err != null);
      return true;

    case '__rsvp_open__':
      final err = await svc.rsvpOpen();
      toast(err ?? 'RSVPs are open again.', error: err != null);
      return true;

    // ── NextUp (ROUNDS-PLAN §1/§2) ───────────────────────────────────────
    case '__next_up_edit__':
      if (!svc.isHost) return true;
      // ONE QUESTION, ONE EDITOR (pattern 8, UX-AUDIT-13): the block's edit
      // opens Settings, where When and Where are one tap apart – it had a
      // dialog of its own for the same day, time and place
      // (next_up_editor.dart, kept as plumbing).
      await showEventDetailsSheet(context, svc);
      return true;

    case '__epoch_history__':
      await showPastRoundsSheet(context, svc);
      return true;

    case '__epoch_rollover__':
      if (!svc.isHost) return true;
      if (!await confirmNextRound(context, svc)) return true;
      final err = await svc.epochRollover();
      toast(
        err == null
            ? nextRoundDoneLine(svc)
            : (err == 'no_epochs' ? 'This event has no per-round state to reset.' : err),
        error: err != null && err != 'no_epochs',
      );
      return true;

    // ── DatePoll ─────────────────────────────────────────────────────────
    case '__date_poll_vote__':
      final collection = map['collection']?.toString() ?? '';
      final date = map['date']?.toString() ?? '';
      if (collection.isEmpty || date.isEmpty) return true;
      final on = map['on'] != false;
      Future<String?> vote() => svc.datePollVote(collection, date, on);
      var err = await vote();
      // A NAME AND AN EMAIL, like a "going": the voter hears the day that is
      // picked. The server's codes drive both prompts.
      if (svc.lastRsvpErrorCode == 'name_required' && context.mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: 'Vote on the date',
          subtitle: 'Your name for the vote, and an email so you hear which day is picked.',
          requireEmail: true,
          actionLabel: 'Vote',
          skipLabel: 'Cancel',
        );
        if (svc.needsOnboarding) return true; // Cancel is an answer
        err = await vote();
        if (err == null) _gatePassed(svc, 'date_vote', 'name');
      }
      if (svc.lastRsvpErrorCode == 'email_required' && context.mounted) {
        await OnboardingDialog.askEmail(
          context,
          svc,
          subtitle: "You'll hear which day is picked for ${svc.appTitle ?? 'the event'}. No account needed.",
        );
        err = await vote();
        if (svc.lastRsvpErrorCode == 'email_required') return true; // Not now
        if (err == null) _gatePassed(svc, 'date_vote', 'email');
      }
      if (err != null) toast(err);
      return true;

    case '__date_poll_lock__':
      final date = map['date']?.toString() ?? '';
      if (date.isEmpty) return true;
      final err = await svc.datePollLock(date);
      toast(err ?? lockedInLine(date), error: err != null);
      // A tbd page's schedule had no date to anchor on, so it sits on whatever
      // day the page was first opened. Settling one is exactly when to offer
      // to bring it across — and it is the case a host would never think to
      // check for themselves.
      if (err == null && context.mounted) await askToMovePlan(context, svc);
      // WALK-LOG Journey 30: the day is the news – asked here, as a save that
      // moves it asks, rather than left to the desk.
      if (err == null && context.mounted && svc.pendingAnnounce != null) await askToTellEveryone(context, svc);
      return true;

    // ── PlaceVote (Sep 25 2026) ─────────────────────────────────────────
    // Putting a place up and voting ask what a date vote asks – a name and
    // an email for a guest on the link, who hears which place is picked.
    case '__place_vote_suggest__':
    case '__place_vote_vote__':
      final collection = map['collection']?.toString() ?? '';
      if (collection.isEmpty) return true;
      final suggest = actionId == '__place_vote_suggest__';
      final option = map['option']?.toString() ?? '';
      if (!suggest && option.isEmpty) return true;
      Future<String?> write() => suggest
          ? svc.placeVoteSuggest(collection, map['place'] ?? '')
          : svc.placeVoteVote(collection, option, map['on'] != false);
      var err = await write();
      if (svc.lastRsvpErrorCode == 'name_required' && context.mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: 'Vote on the place',
          subtitle: 'Your name for the vote, and an email so you hear which place is picked.',
          requireEmail: true,
          actionLabel: suggest ? 'Put it up' : 'Vote',
          skipLabel: 'Cancel',
        );
        if (svc.needsOnboarding) return true; // Cancel is an answer
        err = await write();
        if (err == null) _gatePassed(svc, 'place_vote', 'name');
      }
      if (svc.lastRsvpErrorCode == 'email_required' && context.mounted) {
        await OnboardingDialog.askEmail(
          context,
          svc,
          subtitle: "You'll hear which place is picked for ${svc.appTitle ?? 'the event'}. No account needed.",
        );
        err = await write();
        if (svc.lastRsvpErrorCode == 'email_required') return true; // Not now
        if (err == null) _gatePassed(svc, 'place_vote', 'email');
      }
      if (err != null) toast(err);
      return true;

    case '__place_vote_remove__':
      final collection = map['collection']?.toString() ?? '';
      final option = map['option']?.toString() ?? '';
      if (collection.isEmpty || option.isEmpty) return true;
      final err = await svc.placeVoteRemove(collection, option);
      if (err != null) toast(err, error: true);
      return true;

    // The host settles the place: it becomes the event's venue, and the
    // change notice, the calendar and the map follow from that one write.
    case '__place_vote_lock__':
      final collection = map['collection']?.toString() ?? '';
      final option = map['option']?.toString() ?? '';
      if (collection.isEmpty || option.isEmpty) return true;
      final err = await svc.placeVoteLock(collection, option);
      toast(err ?? 'Settled – everyone can see where it is now.', error: err != null);
      if (err == null && context.mounted && svc.pendingAnnounce != null) await askToTellEveryone(context, svc);
      return true;

    // AvailabilityGrid's lock-in: the other scheduling question. The slot's
    // DAY becomes the event's weekly cadence, server-side and host-only.
    case '__slot_lock__':
      final slot = map['slot']?.toString() ?? '';
      if (slot.isEmpty) return true;
      final slotErr = await svc.slotLock(slot);
      toast(
        slotErr ?? 'Settled – this event now repeats on $slot.',
        error: slotErr != null,
      );
      return true;

    // The page's own vote, settling the event's PLACE. Only the option id
    // and the vote it belongs to travel (an event may carry several votes):
    // the venue and street are the server's to read off the row.
    case '__poll_lock__':
      final option = map['option']?.toString() ?? '';
      final poll = map['poll']?.toString() ?? '';
      if (option.isEmpty || poll.isEmpty) return true;
      final pollErr = await svc.pollLock(option, poll);
      toast(
        pollErr ?? 'Settled – everyone can see where it is now.',
        error: pollErr != null,
      );
      return true;

    // ── Waitlist ─────────────────────────────────────────────────────────
    case '__waitlist_join__':
      final collection = map['collection']?.toString() ?? '';
      if (collection.isEmpty) return true;
      final note = map['note']?.toString() ?? '';
      // DAYS-AND-SLOTS-PLAN §A2: a place in line for full days.
      final days = map['days'] is List
          ? (map['days'] as List).map((e) => e is int ? e : int.tryParse('$e')).whereType<int>().toList()
          : null;
      // F95: the party they were bringing waits with them.
      final party = map['party'] is Map ? Map<String, dynamic>.from(map['party'] as Map) : null;
      Future<String?> send() => svc.waitlistJoin(collection, note, days: days, party: party);
      // A place in line is a seat-to-be: same name + email ask as "going".
      var err = await send();
      if (svc.lastRsvpErrorCode == 'name_required' && context.mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: svc.appTitle != null ? 'Waitlist for ${svc.appTitle}' : "What's your name?",
          subtitle: "Your name for the line, and an email so you hear when a spot opens up.",
          requireEmail: true,
          actionLabel: 'Join the line',
          skipLabel: 'Cancel',
        );
        // Cancel is an answer: the guest chose not to join the line.
        if (svc.needsOnboarding) return true;
        err = await send();
      }
      if (svc.lastRsvpErrorCode == 'email_required' && context.mounted) {
        await OnboardingDialog.askEmail(
          context,
          svc,
          subtitle: "You'll get an email when a spot opens up at ${svc.appTitle ?? 'the event'}. No account needed.",
        );
        err = await send();
        if (svc.lastRsvpErrorCode == 'email_required') return true; // Not now
      }
      toast(err ?? "You're on the waitlist – you'll hear from us when a spot opens up.", error: err != null);
      return true;

    case '__waitlist_leave__':
      final collection = map['collection']?.toString() ?? '';
      final id = map['id']?.toString() ?? '';
      if (collection.isEmpty || id.isEmpty) return true;
      final ok = await svc.waitlistLeave(collection, id);
      if (!ok) toast("Couldn't leave the waitlist.");
      return true;

    // ── Guestbook / Reviews / QABox / StickerWall ────────────────────────
    case '__guestbook_sign__':
      final collection = map['collection']?.toString() ?? '';
      final text = map['text']?.toString() ?? '';
      if (collection.isEmpty || text.trim().isEmpty) return true;
      final ok = await svc.guestbookSign(collection, text);
      // AN ACCOUNT (owner, Sep 25 2026): after-event words that stay on the
      // Memories page, like photos.
      if (!ok && svc.lastRsvpErrorCode == 'sign_in_required' && onSignIn != null) {
        // WALK 2026-10-09 F01: the words go with them through the sign-in
        // and are signed when they land back on the event as themselves
        // (MiniappScreen's `_replayGuestbookDraft`).
        // Not awaited: the sign-in must never wait on the device's storage.
        unawaited(GuestbookDraft.save(buildId: svc.buildId, collection: collection, text: text));
        onSignIn('Sign the guestbook', 'Sign in to sign the guestbook for ${svc.appTitle ?? 'this event'} – your words come with you and go up once you are in.');
        return true;
      }
      if (!ok) {
        final code = svc.lastRsvpErrorCode;
        toast(code == 'sign_in_required'
            ? 'Sign in to sign the guestbook.'
            : code == null
                ? "Couldn't sign the guestbook – check your connection and try again. Your words are still there."
                : "Couldn't sign the guestbook.");
      }
      return true;

    case '__host_list_op__':
      final err = await svc.hostListOp(Map<String, dynamic>.from(map));
      if (err != null) toast(err, error: true);
      return true;

    case '__sticker_remove__':
      final collection = map['collection']?.toString() ?? '';
      final id = map['id']?.toString() ?? '';
      if (collection.isEmpty || id.isEmpty) return true;
      await svc.stickerRemove(collection, id);
      return true;

    case '__review_submit__':
      final collection = map['collection']?.toString() ?? '';
      final stars = map['stars'] is int ? map['stars'] as int : int.tryParse('${map['stars']}') ?? 0;
      final text = map['text']?.toString() ?? '';
      if (collection.isEmpty || stars <= 0 || text.trim().isEmpty) return true;
      final err = await svc.reviewSubmit(collection, stars, text);
      // AN ACCOUNT (owner, Sep 25 2026), like the guestbook.
      if (err != null && svc.lastRsvpErrorCode == 'sign_in_required' && onSignIn != null) {
        // Walk Oct 10 2026, F20: the stars and words go with them, as the
        // guestbook's do, and go up when they land back on the event.
        unawaited(GuestbookDraft.save(buildId: svc.buildId, collection: collection, text: text, stars: stars));
        onSignIn('Leave a review', 'Sign in to review ${svc.appTitle ?? 'this event'} – your stars and words come with you and go up once you are in.');
        return true;
      }
      if (err != null) toast(err);
      return true;

    case '__qa_submit__':
      final collection = map['collection']?.toString() ?? '';
      final question = map['question']?.toString() ?? '';
      if (collection.isEmpty || question.trim().isEmpty) return true;
      var ok = await svc.qaSubmit(collection, question);
      // A NAME (owner, Sep 25 2026) – the server asks only when the box is not
      // anonymous.
      if (!ok && svc.lastRsvpErrorCode == 'name_required' && context.mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: "What's your name?",
          subtitle: "So the host knows who's asking.",
          actionLabel: 'Send',
          skipLabel: 'Cancel',
        );
        if (svc.needsOnboarding) return true; // Cancel is an answer
        ok = await svc.qaSubmit(collection, question);
        if (ok) _gatePassed(svc, 'question', 'name');
      }
      toast(ok ? "Question sent – it shows up once it's answered." : "Couldn't send that.");
      return true;

    case '__report_guestbook__':
    case '__report_review__':
    case '__report_audio__':
      final kind = actionId == '__report_guestbook__'
          ? 'guestbook'
          : (actionId == '__report_review__' ? 'review' : 'audio');
      final id = (map['id'] ?? map['url'])?.toString() ?? '';
      if (id.isEmpty) return true;
      // UX-AUDIT-6 M2: an entry or a review goes to the HOSTS' review screen
      // (and the platform's copy), not only to the platform's inbox.
      if (kind != 'audio') {
        final err = await svc.reportItem(kind, id, collection: map['collection']?.toString());
        toast(err ?? 'Thanks – the hosts will take a look.', error: err != null);
        return true;
      }
      final ok = await svc.reportContent(kind, id);
      toast(ok ? 'Thanks – this has been reported for review.' : "Couldn't submit the report.");
      return true;

    // ── Currently / MediaCard ────────────────────────────────────────────
    case '__currently_add__':
      final err = await svc.currentlyAdd(
        map['key']?.toString() ?? '',
        map['kind']?.toString() ?? 'other',
        map['title']?.toString() ?? '',
      );
      if (err != null) toast(err, error: true);
      return true;

    case '__media_link_resolve__':
      final key = map['key']?.toString() ?? '';
      final input = map['input']?.toString() ?? '';
      if (key.isEmpty || input.isEmpty) return true;
      final err = await svc.resolveMediaLink(key, input, map['hint']?.toString() ?? 'music');
      if (err != null) toast(err, error: true);
      return true;
  }
  return false;
}

/// The guest's own answer. A nameless guest is asked for a name first (the
/// lazy-identity rule: the ask comes at the first identity-bearing act, and
/// an RSVP is one), then the answer is retried once. A "going" reply offers
/// the calendar file.
// FACTS-HANDOFF §1 — pick, upload, and put them in the drop.
//
// MULTIPLE BY DEFAULT, because the behaviour this exists for is somebody
// emptying last night's camera roll, and one-at-a-time turns that into
// twenty round trips through a picker. They go up in order and the list
// repaints as each lands (the server pushes the new list to every open
// socket), so a slow connection shows progress rather than a frozen sheet.
//
// PHOTOS AND VIDEOS (Sep 16 2026). One picker for both, because a camera roll
// is both. A picture takes the presigned path below; a clip goes to Stream the
// way every video in the product does — compressed on the device, uploaded
// resumably with a live percentage, transcoded so it plays everywhere.
//
// THE PRESIGN IS BUILD-SCOPED (`request_memory_upload_url`) but user-scoped
// underneath: `Uploads.presign/4` takes an account id, validates the content
// type against the extension, and hands back a `/files/` URL that the server
// recognises as its own — which is what lets `memory_add` refuse a link the
// platform did not mint. A clip is accepted only as a Stream upload minted for
// the same account. A link-only guest never gets here (the button is not
// drawn for them); if they somehow do, the server answers with the sign-in
// line and that is what they see.
const _memoryMimeByExt = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
  'gif': 'image/gif',
};

const _memoryVideoExts = {'mp4', 'mov', 'm4v', 'webm', '3gp', 'mkv', 'avi'};

/// AFTER-PLAN §4 — the documents a files drop takes. PDF only, because it is
/// the one document kind the upload system signs and verifies; offering a
/// .docx here would be offering something the server refuses at the link.
const _memoryDocExts = {'pdf'};

const _memoryBatchCap = 20;

/// The same ceiling VideoEmbed uses, on the size AFTER compression.
const _memoryVideoCap = 200 * 1000 * 1000;

Future<void> _memoryAdd(
  BuildContext context,
  BuildChannelService svc,
  void Function(String, {bool error}) toast,
) async {
  try {
    // NATIVE reads from disk (a clip never sits whole in memory); the web has
    // no paths, so it keeps bytes.
    //
    // AFTER-PLAN §4: a drop that takes files (the server says so on the
    // payload) opens a picker that also offers a PDF. `FileType.media` cannot
    // name a document, so that case lists its extensions instead — the media
    // ones plus PDF — and a photos-only drop keeps the picker it always had.
    final takesFiles = svc.memories['files'] == true;
    final result = takesFiles
        ? await FilePicker.platform.pickFiles(
            type: FileType.custom,
            allowedExtensions: [
              ..._memoryMimeByExt.keys,
              'heic',
              'heif',
              ..._memoryVideoExts,
              ..._memoryDocExts,
            ],
            allowMultiple: true,
            withData: kIsWeb,
          )
        : await FilePicker.platform.pickFiles(
            type: FileType.media,
            allowMultiple: true,
            withData: kIsWeb,
          );
    if (result == null || result.files.isEmpty) return;

    final picked = result.files;
    final files = picked.take(_memoryBatchCap).toList();
    var added = 0;
    var videos = 0;
    var docs = 0;
    String? lastError;

    for (final file in files) {
      final ext = (file.extension ?? '').toLowerCase();

      if (takesFiles && _memoryDocExts.contains(ext)) {
        final err = await _memoryAddDoc(svc, file);
        if (err == null) {
          docs++;
        } else {
          lastError = err;
        }
        continue;
      }

      if (_memoryVideoExts.contains(ext)) {
        if (!context.mounted) return;
        final err = await _memoryAddVideo(context, svc, file);
        if (err == null) {
          videos++;
        } else {
          lastError = err;
        }
        continue;
      }

      // An iPhone HEIC photo goes up as a JPEG (MEDIA-AUDIT U7).
      if (isHeicExt(ext)) {
        final raw = file.bytes ?? await _readPicked(file);
        if (raw == null) continue;
        final heic = await uploadableHeic(Uint8List.fromList(raw), file.name);
        if (heic == null) {
          lastError = kHeicUnreadable;
          continue;
        }
        final err = await _memoryAddPicture(svc, heic.$1, heic.$2, 'image/jpeg');
        if (err == null) {
          added++;
        } else {
          lastError = err;
        }
        continue;
      }

      final contentType = _memoryMimeByExt[ext];
      if (contentType == null) {
        lastError = takesFiles
            ? 'Use a photo (PNG, JPG, WEBP, GIF), a video or a PDF.'
            : 'Use a photo (PNG, JPG, WEBP, GIF) or a video.';
        continue;
      }

      final raw = file.bytes ?? await _readPicked(file);
      if (raw == null) continue;
      // Shrunk BEFORE the presign: the link is signed for exactly these bytes.
      final bytes = await UserChannelService.prepareUploadBytes(raw, contentType);

      final urls = await svc.requestMemoryUploadUrl(file.name, contentType, size: bytes.length);
      if (urls == null) {
        lastError = svc.lastMemoryError ?? "Couldn't start that upload.";
        continue;
      }

      try {
        await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, contentType);
      } catch (_) {
        lastError = "Couldn't upload that one – check your connection.";
        continue;
      }

      final err = await svc.memoryAdd(urls['file_url']!);
      if (err != null) {
        lastError = err;
        continue;
      }
      added++;
    }

    // Say what was dropped rather than letting the 21st file vanish.
    final over = picked.length - files.length;
    final parts = <String>[
      if (added > 0) added == 1 ? 'Added 1 photo.' : 'Added $added photos.',
      if (docs > 0) docs == 1 ? 'Added 1 file.' : 'Added $docs files.',
      if (videos > 0) videos == 1 ? 'Your video is uploading.' : 'Your $videos videos are uploading.',
      if (over > 0) 'Up to $_memoryBatchCap at a time – add the other $over next.',
    ];
    if (parts.isNotEmpty && (added > 0 || videos > 0 || docs > 0)) {
      toast(parts.join(' '));
    } else if (lastError != null) {
      toast(lastError, error: true);
    }
  } catch (e) {
    debugPrint('memory add failed: $e');
    toast("Couldn't add those – try again.", error: true);
  }
}

/// One converted picture into the drop (MEDIA-AUDIT U7): the same three steps
/// as any photo – a signed link, the bytes, the add. Null on success.
Future<String?> _memoryAddPicture(BuildChannelService svc, Uint8List raw, String name, String contentType) async {
  final bytes = await UserChannelService.prepareUploadBytes(raw, contentType);
  final urls = await svc.requestMemoryUploadUrl(name, contentType, size: bytes.length);
  if (urls == null) return svc.lastMemoryError ?? "Couldn't start that upload.";
  try {
    await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, contentType);
  } catch (_) {
    return "Couldn't upload that one – check your connection.";
  }
  return svc.memoryAdd(urls['file_url']!);
}

/// ONE DOCUMENT into a files drop (AFTER-PLAN §4). The same three steps as a
/// photo — a signed link, the bytes, the add — minus the shrink, which is for
/// pictures, and with the file's own name as the caption so the drop can say
/// what it is. Returns null on success, else the line to show.
Future<String?> _memoryAddDoc(BuildChannelService svc, PlatformFile file) async {
  final bytes = file.bytes ?? await _readPicked(file);
  if (bytes == null) return "Couldn't read that file.";

  final urls = await svc.requestMemoryUploadUrl(file.name, 'application/pdf', size: bytes.length);
  if (urls == null) return svc.lastMemoryError ?? "Couldn't start that upload.";

  try {
    await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, 'application/pdf');
  } catch (_) {
    return "Couldn't upload that one – check your connection.";
  }

  return svc.memoryAdd(urls['file_url']!, file: true, caption: file.name);
}

Future<List<int>?> _readPicked(PlatformFile file) async {
  final source = await fileVideoSource(file.path);
  if (source == null) return null;
  return source.read(0, source.length);
}

// ONE CLIP. The row goes in as soon as the upload has STARTED — Stream shows
// its own "processing" state until the bytes land, and the playback URL is
// fixed from the moment the upload is minted — so the drop shows the video
// while it uploads, with the percentage in a snackbar that outlives this call.
Future<String?> _memoryAddVideo(BuildContext context, BuildChannelService svc, PlatformFile file) async {
  final messenger = ScaffoldMessenger.of(context);

  VideoByteSource? source;
  if (kIsWeb) {
    if (file.bytes != null) source = MemoryVideoSource(file.bytes!);
  } else {
    final compressed = await maybeCompressVideo(file.path, file.size);
    source = await fileVideoSource(compressed ?? file.path);
    if (source == null && file.bytes != null) source = MemoryVideoSource(file.bytes!);
  }
  if (source == null) return "Couldn't read that video.";
  if (source.length > _memoryVideoCap) {
    return 'That video is over 200 MB even after compressing – trim it and try again.';
  }

  final urls = await svc.requestMemoryVideoUpload(source.length);
  if (urls == null) return svc.lastMemoryError ?? "Video uploads aren't set up yet.";

  final progress = ValueNotifier<double>(0);
  final bar = messenger.showSnackBar(
    mimiVoice(
      SnackBar(
        content: VideoUploadSnack(progress: progress),
        duration: const Duration(hours: 2),
      ),
    ),
  );

  final src = source;
  final upload = TusVideoUploader.upload(urls['tus_url']!, src, onProgress: (p) => progress.value = p);

  final err = await svc.memoryAdd(urls['playback_url']!, video: true);
  if (err != null) {
    bar.close();
    return err;
  }

  upload.then((r) {
    bar.close();
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text(r.ok
            ? 'Video uploaded – it can take a moment to be ready to play.'
            : "That video didn't finish uploading – ${r.error}. Take it down and add it again."),
        backgroundColor: r.ok ? null : Colors.red,
      ),
    );
  });
  return null;
}

/// OPEN THE DROP full screen at one item — photos and clips together, with
/// the heart, the cover (hosts) and save. The live payload is read at the tap,
/// so what opens is what the event holds now.
Future<void> _memoryOpen(BuildContext context, BuildChannelService svc, int index) async {
  final data = svc.memories;
  final items = (data['items'] as List? ?? const [])
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .where((i) {
        final kind = '${i['kind'] ?? 'image'}';
        return (kind == 'image' || kind == 'video') && '${i['url'] ?? ''}'.isNotEmpty;
      })
      .toList();
  if (items.isEmpty || !context.mounted) return;

  await showMediaSet(
    context,
    items: items,
    initialIndex: index.clamp(0, items.length - 1),
    hooks: _dropHooks(svc),
    canPin: data['can_pin'] == true,
    pin: data['pin']?.toString() ?? '',
  );
}

MediaHooks _dropHooks(BuildChannelService svc) => MediaHooks(
      onLike: svc.memories['can_like'] == true
          ? (item, liked) => svc.memoryLike(mediaRef(item), liked: liked)
          : null,
      onPin: (item, ref) => svc.memoryPin(ref),
      downloadUrl: svc.mediaDownloadUrl,
      zipUrl: svc.memoryZipUrl,
      album: svc.appTitle,
      buildId: svc.buildId,
      // UX-AUDIT-6 M2: a host takes a picture down themselves; everybody else
      // asks the hosts.
      onReport: svc.isHost ? null : (item, reason) => svc.reportItem('photo', mediaRef(item), reason: reason),
    );

Future<void> _rsvpSet(
  BuildContext context,
  BuildChannelService svc,
  Map<String, dynamic> map,
  void Function(String, {bool error}) toast,
) async {
  final status = map['status']?.toString() ?? '';
  if (status.isEmpty) return;
  // UX-AUDIT-5 H2: absent stays absent, so an answer that chose no party
  // size leaves the stored one alone (it used to become +0).
  final plusOnes = map['plus_ones'] is int
      ? map['plus_ones'] as int
      : (map.containsKey('plus_ones') ? int.tryParse('${map['plus_ones']}') : null);
  final note = map['note']?.toString();
  final needs = map['needs'] is Map ? Map<String, dynamic>.from(map['needs'] as Map) : null;
  final remember = map['remember'] == true;
  final transport = map['transport']?.toString();
  final spareSeats = map['spare_seats'] is int ? map['spare_seats'] as int : int.tryParse('${map['spare_seats']}') ?? 0;
  final answers = map['answers'] is Map ? Map<String, dynamic>.from(map['answers'] as Map) : null;
  // GUESTS §1: the names of the people they are bringing. Threaded here AND
  // in the service on purpose — transport was collected by the step and
  // consumed by the server with these two lines missing in between, so every
  // answer was silently dropped for weeks.
  final guests = map['guests'] is List
      ? (map['guests'] as List).map((e) => '$e').toList()
      : null;

  final item = map['item']?.toString();
  // UX-AUDIT-3 M6: "every week" – threaded like guests, for the same reason.
  final every = map['every'] is bool ? map['every'] as bool : null;
  // MULTIDAY-PLAN §4: the days of a several-day event a going guest picked.
  // Threaded here AND in the service, the lesson guests and transport taught.
  final days = map['days'] is List
      ? (map['days'] as List).map((e) => e is int ? e : int.tryParse('$e')).whereType<int>().toList()
      : null;
  // P2P-PLAN §2 and VIRTUAL-PLAN §M4: lift-sharing consent and which way a
  // guest is coming to a hybrid event. The RSVP card has always sent both and
  // the server has always consumed both; this hop dropped them, so neither
  // answer was ever saved. Absent stays absent – it leaves the stored answer
  // alone, which is the rule the card follows.
  final shareTransport = map['share_transport'] is bool ? map['share_transport'] as bool : null;
  final mode = map['mode'] is String && (map['mode'] as String).isNotEmpty ? map['mode'] as String : null;
  // UX-AUDIT-6 M1: the plus-ones who left an email – threaded here AND in the
  // service, the lesson guests and transport taught.
  final companions = map['companions'] is List
      ? (map['companions'] as List)
          .whereType<Map>()
          .map((c) => {'name': '${c['name'] ?? ''}', 'email': '${c['email'] ?? ''}'})
          .toList()
      : null;
  // TEAMS: the team's name, threaded here AND in the service (the lesson
  // guests and transport taught). Absent leaves the stored name alone.
  final team = map['team'] is String ? map['team'] as String : null;
  Future<String?> send() => svc.rsvpSet(
        status,
        plusOnes: plusOnes,
        note: note,
        needs: needs,
        remember: remember,
        item: item,
        transport: transport,
        spareSeats: spareSeats,
        answers: answers,
        guests: guests,
        every: every,
        days: days,
        shareTransport: shareTransport,
        mode: mode,
        companions: companions,
        team: team,
      );

  // A GOING IS A GOING (owner, Oct 2 2026): the name ask for a going/maybe
  // offers an email – optional – for the reminders and the host's updates;
  // the answer is saved either way. A "no" stays name-only.
  final needsReach = status == 'going' || status == 'maybe';
  var askedName = false;

  // A NEW ACCOUNT WITH NO NAME is asked before its answer puts "Mimi user"
  // on the guest list (walk, Journey 14).
  final me = UserChannelService.active;
  if (status != 'clear' && me?.myProfile?.hasDisplayName == false && context.mounted) {
    await askAccountName(context, (name) => me!.updateProfile({'signature_name': name}));
    if (!context.mounted) return;
  }

  var err = await send();
  if (svc.lastRsvpErrorCode == 'name_required' && context.mounted) {
    askedName = true;
    await OnboardingDialog.show(
      context,
      svc,
      title: status == 'no'
          ? (svc.appTitle != null ? "Can't make it to ${svc.appTitle}?" : "What's your name?")
          : (svc.appTitle != null ? 'RSVP to ${svc.appTitle}' : "What's your name?"),
      subtitle: needsReach
          ? 'Your name for the guest list – and an email if you want reminders and updates from the host.'
          : 'Add your name so the host knows.',
      actionLabel: status == 'going' ? "I'm in" : 'Send',
      skipLabel: 'Cancel',
    );
    // CANCEL IS AN ANSWER, not an error (walk, Sep 23): a guest who backed
    // out of the name ask was shown the server's refusal – "Add your name so
    // the host knows who's coming" – in red, on a Can't. Nothing was sent, and
    // that is what they chose; the card is as they left it.
    if (svc.needsOnboarding) return;
    err = await send();
  }
  if (svc.lastRsvpErrorCode == 'email_required' && context.mounted) {
    await OnboardingDialog.askEmail(
      context,
      svc,
      subtitle: 'Reminders and updates about ${svc.appTitle ?? 'the event'} go here. No account needed.',
    );
    err = await send();
    if (svc.lastRsvpErrorCode == 'email_required') return; // they chose Not now
  }

  if (err != null) {
    toast(err, error: svc.lastRsvpErrorCode != 'closed' && svc.lastRsvpErrorCode != 'full');
    return;
  }

  // The answer is in. A guest the host has no way to reach is asked once –
  // never right after a name ask that already offered the field.
  if (svc.lastRsvpAskEmail && !askedName && context.mounted) {
    await OnboardingDialog.askEmail(
      context,
      svc,
      title: 'Want reminders?',
      subtitle: "Your answer is in. Leave an email and the host's updates and reminders for ${svc.appTitle ?? 'the event'} reach you – no account needed.",
    );
  }

  // UX-AUDIT M1: an answer waiting on the host is not a seat. It used to get
  // the same "You're in! · Add to calendar" as a real one.
  if ((status == 'going' || status == 'maybe') && svc.lastRsvpApproval == 'pending') {
    toast("Sent – the host lets people in one by one, and you'll hear when you're in.");
  } else if (status == 'going' && svc.lastRsvpIcsUrl != null && context.mounted) {
    final ics = svc.lastRsvpIcsUrl!;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(
        content: const Text("You're in!"),
        action: SnackBarAction(label: 'Add to calendar', onPressed: () => openExternalUrl(ics)),
      ),
    );
  } else if (status == 'clear') {
    toast('Your answer was removed.');
  } else if (status == 'going') {
    // A YES WITH NO CALENDAR FILE IS STILL A YES. This used to fall through to
    // the line below and tell somebody who had just said Going "sorry you
    // can't make it" – on every event with no calendar shape (a date still
    // being decided), on one whose calendar gate does not admit them, and on
    // any answer whose approval is not "approved".
    toast("You're in!");
  } else {
    toast(status == 'maybe' ? 'Marked as maybe – change it any time.' : 'Got it – sorry you can\'t make it.');
  }
}
