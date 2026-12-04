// lib/widgets/edit_facts_prompt.dart
//
// TIME-SHAPE-PLAN §1 — A FACT CHANGE TYPED INTO THE EDIT BOX.
//
// "Move it to the 12th", "make it $15", "it's at Rosa's now", "make it
// weekly": the event's date, place, price, spots, who can get in and kind are
// PLATFORM FACTS, not page text, and the server now reads them out of the
// edit box's words (Autogenesis.EditFacts). The response matches the door:
//
//   * in edit mode the change is STAGED in the draft and listed as its own
//     lines in the Publish step – Publish is the confirmation, then the same
//     "Move the plan too?" / "Tell everyone?" moments a Settings save runs;
//   * outside a draft the owner gets the same one-tap card Ask Mimi and
//     Settings use (`applyFactChangeFlow` – the server's words).
//
// This file never words a change itself: every line, title and refusal comes
// from the server, so the edit box, Ask Mimi and Settings cannot describe the
// same act differently.

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'link_keep_sheet.dart' show showLinkKeepSheet;
import 'mimi_ui.dart';
import 'plan_move_prompt.dart';
import 'stale_words_prompt.dart';
import 'setup_facts_block.dart' show confirmVoteRemoval;
import 'time_shape_flows.dart' show applyFactChangeFlow, askToTellEveryone, runItAgainFlow;

/// The screen's handler for an `edit_facts` push (queued as an effect by the
/// service). `staged` has already updated the draft's lines; this says so.
///
/// [quiet]: the change came from Make it yours' Ask box, whose own reply
/// already says what was staged or why not (AI-DOOR audit, Sep 29 2026) –
/// only the steps that need the host (a card, Run it again) still show.
Future<void> handleEditFactsEffect(
  BuildContext context,
  BuildChannelService svc,
  Map<String, dynamic> effect, {
  bool quiet = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) {
    if (!quiet) messenger.showSnackBarCapped(SnackBar(content: Text(text)));
  }

  switch (effect['kind']) {
    case 'staged':
      final lines = effect['lines'] is List ? effect['lines'] as List : const [];
      if (lines.isEmpty) {
        say('Taken out of your draft – nothing about the event changes.');
      } else {
        say(
          effect['rebuilding'] == true
              ? 'In your draft – it changes when you save. Mimi is updating the draft to match.'
              : 'In your draft – it changes when you save.',
        );
      }

    case 'proposal':
      final change = effect['change'];
      if (change is! Map || !context.mounted) return;
      await applyFactChangeFlow(context, svc, Map<String, dynamic>.from(change), door: 'edit_box');

    case 'clone':
      await offerRunItAgain(context, svc, '${effect['message'] ?? ''}', effect['shape']?.toString());

    default:
      // refused / same: the server's own sentence.
      final text = effect['message']?.toString();
      if (text != null && text.isNotEmpty) say(text);
  }
}

/// A change that is really a new occasion: say so, and offer the copy.
Future<void> offerRunItAgain(
  BuildContext context,
  BuildChannelService svc,
  String message,
  String? shape,
) async {
  if (!context.mounted) return;
  final go = await showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      title: const Text('Run it again?'),
      content: SizedBox(
        width: 400,
        child: Text(
          message.isEmpty ? 'That would be a new occasion – run it again and keep this one as it was.' : message,
          style: const TextStyle(fontSize: MimiType.body, height: 1.35),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dctx).pop(false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.of(dctx).pop(true), child: const Text('Run it again')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  await runItAgainFlow(context, svc, shape: shape, door: 'edit_box');
}

/// After `publishDraft`: the facts' part of the answer. Written facts get the
/// same after-save moments Settings runs; a fact that could not be written
/// says why (it is still in the draft), and answered votes are asked about
/// and, on a yes, published again.
Future<void> afterDraftPublish(
  BuildContext context,
  BuildChannelService svc, {
  bool resume = false,
}) async {
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final error = svc.publishFactError;

  // ONE-PANEL-PLAN §4: a setting Save could not write (a day that passed
  // while it waited) is still waiting, with what came after it – said, and
  // everything that did land carries on below.
  final held = svc.publishSettingsError;
  if (held != null) {
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text("${held['message'] ?? "Couldn't save a setting"} – it's still waiting in your edits."),
        backgroundColor: Colors.red,
      ),
    );
  }

  if (error == null) {
    if (svc.publishedFactLines.isEmpty) return;
    // Published "make it invite-only": who came by the link, first – the
    // same page every other door opens.
    if (svc.publishedLinkParticipants > 0) {
      await showLinkKeepSheet(
        context,
        svc,
        count: svc.publishedLinkParticipants,
        door: 'edit_box',
      );
      if (!context.mounted) return;
    }
    await askToMovePlan(context, svc);
    if (!context.mounted) return;
    await askToUpdateWords(context, svc);
    if (!context.mounted) return;
    if (svc.pendingAnnounce != null) await askToTellEveryone(context, svc);
    return;
  }

  switch (error['code']) {
    case 'votes_cast':
      final votes = error['votes'] is num ? (error['votes'] as num).toInt() : 0;
      final yes = await confirmVoteRemoval(context, '${error['kind'] ?? ''}', votes);
      if (!yes || !context.mounted) return;
      final status = await svc.publishDraft(resume: resume, confirmRetract: true);
      if (!context.mounted) return;
      if (status == 'failed' && svc.publishFactError == null) {
        messenger.showSnackBarCapped(const SnackBar(content: Text("Couldn't save – try again.")));
        return;
      }
      // Once: a second votes_cast after a yes is not asked again.
      if (svc.publishFactError?['code'] == 'votes_cast') return;
      await afterDraftPublish(context, svc, resume: resume);

    case 'clone':
      await offerRunItAgain(context, svc, '${error['message'] ?? ''}', error['shape']?.toString());

    default:
      messenger.showSnackBarCapped(
        SnackBar(
          content: Text("${error['message'] ?? "Couldn't change the event"} – it's still in your draft."),
          backgroundColor: Colors.red,
        ),
      );
  }
}

/// The staged fact changes as the Publish step lists them:
/// "Date   Saturday, Nov 30 → Thursday, Dec 12". Nothing when none are staged.
class DraftFactLines extends StatelessWidget {
  const DraftFactLines({
    super.key,
    required this.lines,
    this.textColor = kMimiText,
    this.mutedColor = kMimiMuted,
    this.heading = 'Event details',
  });

  final List<Map<String, dynamic>> lines;
  final Color textColor;
  final Color mutedColor;
  final String? heading;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              heading!,
              style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800, color: textColor),
            ),
          ),
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '${l['label'] ?? ''}: ',
                    style: TextStyle(fontWeight: FontWeight.w700, color: textColor),
                  ),
                  TextSpan(text: '${l['from'] ?? ''}', style: TextStyle(color: mutedColor)),
                  TextSpan(text: ' → ', style: TextStyle(color: mutedColor)),
                  TextSpan(text: '${l['to'] ?? ''}', style: TextStyle(color: textColor)),
                ],
              ),
              style: const TextStyle(fontSize: MimiType.rowLine, height: 1.35),
            ),
          ),
      ],
    );
  }
}
