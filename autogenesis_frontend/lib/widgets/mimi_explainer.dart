// lib/widgets/mimi_explainer.dart
//
// WHO IS MIMI — the small card a guest opens by tapping "Mimi" on her notices
// in the event's group chat. ONE DOOR (owner, Sep 17 2026): Mimi already is
// there, so that is where her card is. The "Who's Mimi?" links on Alerts rows,
// on Messages → Just you rows and at the end of the chat's introduction line
// were removed as overdone – the signature ("Mimi, for Sam:") and the one
// introduction already give a guest the context.
//
// The server introduces Mimi once per guest, the first time she speaks to
// them (Autogenesis.MimiIntro). This is the slightly longer answer.
//
// Every sentence must stay true, in Mimi's own friendly voice: guests only
// ever receive words a host approved, sent in the host's name; and there is no
// guest-facing assistant, so nobody can chat with her.

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'mimi_star.dart';
import 'mimi_panel_theme.dart';
import 'house_palette.dart';

const String kMimiExplainerTitle = "Who's Mimi?";

/// One row of the explainer: an icon, a short bold line and the sentence.
typedef MimiExplainerLine = ({IconData icon, String title, String body});

/// THE COPY, for every door. [hostName] and [eventTitle] fall back to "the
/// host" and "this event" when a door does not know them.
List<MimiExplainerLine> mimiExplainerLines({String? hostName, String? eventTitle}) {
  final host = (hostName ?? '').trim().isEmpty ? null : hostName!.trim();
  final event = (eventTitle ?? '').trim().isEmpty ? 'this event' : eventTitle!.trim();
  final who = host ?? 'the host';
  final whose = host == null ? "The host's" : "$host's";
  // IN MIMI'S OWN VOICE, and friendly (owner, Sep 17 2026) – the same hello the
  // server's introduction line opens with. Every sentence still true.
  //
  // TWO ROWS, NOT FOUR (owner, Sep 17 2026: "this has been overdone"). The
  // point is context, not a disclaimer. "Okayed everything" folded into the
  // first row – every message already says whose it is ("Mimi, for Sam:") –
  // and the mute advice went: it belongs beside the mute switch, not in an
  // introduction.
  return [
    (
      icon: Icons.auto_awesome,
      title: '$whose helper for $event',
      body: 'I send the reminders and updates $who set up.',
    ),
    (
      icon: Icons.speaker_notes_off_outlined,
      title: 'Questions? Ask $who',
      body: "I can't chat back – $who can.",
    ),
  ];
}

/// Open the explainer. [door] is where it was opened from – `chat`, the one
/// door since Sep 17 2026 – for `mimi_explainer_opened`. [tokens] is the
/// event's palette; null draws the platform sheet in the house colours.
///
/// THE HOUSE CHROME, not a sheet of its own (DESIGN-SYSTEM.md). Inside an event
/// it is an event panel page (`showEventPanel`): a panel from the right on a
/// wide screen, a tall sheet on a device, and pushed onto Messages when it is
/// opened from there, so back returns to the thread. On home it is the platform
/// adaptive sheet the You sheet uses.
Future<void> showMimiExplainer(
  BuildContext context, {
  required String door,
  int? buildId,
  String? hostName,
  String? eventTitle,
  DesignTokens? tokens,
  bool viewerIsHost = false,
}) {
  FunnelClient.instance.track(
    'mimi_explainer_opened',
    buildId: buildId,
    props: {'door': door, 'host': viewerIsHost},
  );

  if (tokens != null) {
    return showEventPanel<void>(
      context: context,
      tokens: tokens,
      barrierLabel: kMimiExplainerTitle,
      builder: (_) => EventPanelPage(
        title: kMimiExplainerTitle,
        child: MimiExplainerBody(hostName: hostName, eventTitle: eventTitle, tokens: tokens),
      ),
    );
  }

  return showAdaptiveSheet<void>(
    context: context,
    maxWidth: 440,
    showDragHandle: true,
    backgroundColor: context.house.ground,
    barrierLabel: kMimiExplainerTitle,
    builder: (sheetCtx) => MimiPanelTheme(
      child: MimiExplainerSheet(hostName: hostName, eventTitle: eventTitle),
    ),
  );
}

/// The explainer's rows: ONE card, rows split by hairlines, each with its icon
/// in a dot. [tokens] null draws the house colours.
class MimiExplainerBody extends StatelessWidget {
  const MimiExplainerBody({super.key, this.hostName, this.eventTitle, this.tokens});

  final String? hostName;
  final String? eventTitle;
  final DesignTokens? tokens;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final text = t?.text ?? context.house.text;
    final muted = t?.textMuted ?? context.house.muted;
    final lines = mimiExplainerLines(hostName: hostName, eventTitle: eventTitle);

    return EventPanelCard(
      tokens: t,
      platform: t == null,
      indent: 64,
      children: [
        for (final (i, l) in lines.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The row that says who Mimi is wears her face – calm, in its
                // disc: guests open this from the chat.
                if (i == 0) const MimiStar(size: 36) else eventPanelIconDot(t, l.icon, house: context.house),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.title,
                        style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.body,
                        style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The platform sheet's body (Alerts on home): the house title, the rows and
/// the one main action. The drag handle and the frame are the adaptive sheet's.
class MimiExplainerSheet extends StatelessWidget {
  const MimiExplainerSheet({super.key, this.hostName, this.eventTitle});

  final String? hostName;
  final String? eventTitle;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const MimiPanelTitle(title: kMimiExplainerTitle, icon: Icons.auto_awesome, fontSize: MimiType.panelTitle),
          const SizedBox(height: 14),
          MimiExplainerBody(hostName: hostName, eventTitle: eventTitle),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: MimiPrimaryButton(
              label: 'Got it',
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
        ],
      ),
    );
  }
}
