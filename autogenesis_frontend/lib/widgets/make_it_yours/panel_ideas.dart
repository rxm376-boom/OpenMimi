// lib/widgets/make_it_yours/panel_ideas.dart
//
// MIMI'S IDEAS in Make it yours – the top of the "Add to it" page
// (ONE-PANEL-PLAN §2), and what is being built in the meantime.
//
// THE DESK'S OWN LIST, SHOWN WHERE THE HOST IS ADDING THINGS. A new event
// starts from a generic page for its shape; what makes it THIS event – the
// bracket, the carpool board, the menu vote – arrives as an idea. Nothing new
// underneath: `svc.additions` is the list the desk's "Ideas for this event"
// draws (`Shape.additions_for`), Add is the same `accept_addition` lane (door
// `dock`, telemetry only) and "Not for this event" the same `decline_idea`,
// so an idea added or turned down here is gone from the desk too.
//
// ONE GROUP PER PAGE, following the Plans / Memories tab the host is on:
// "Add to it" adds to the page showing, so its ideas are that page's (the
// groups came from AI-DOOR-PLAN, Sep 25 2026). With no page given, both.
//
// (Moved here from the Make it yours dock, which this panel replaced.)

import 'package:flutter/material.dart';

import '../../renderer/design_tokens.dart';
import '../../services/build_channel_service.dart';
import '../event_panel.dart';
import '../idea_groups.dart';
import '../mimi_ui.dart';

class PanelIdeas extends StatelessWidget {
  const PanelIdeas({
    super.key,
    required this.svc,
    required this.tokens,
    this.page,
    this.onAnswered,
  });

  final BuildChannelService svc;
  final DesignTokens tokens;

  /// 'plans' or 'memories' – only that page's ideas. Null: both.
  final String? page;

  /// An idea added or turned down here (for the panel's close telemetry).
  final VoidCallback? onAnswered;

  /// How many ideas the panel offers for [page] – the "Add to it" row's count.
  static int countFor(BuildChannelService svc, {String? page}) => groupIdeas(svc.additions)
      .where((g) => page == null || g.key == page)
      .fold<int>(0, (n, g) => n + g.value.take(g.key == 'plans' ? 2 : 1).length);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final groups = groupIdeas(svc.additions).where((g) => page == null || g.key == page).toList();
        final adding = svc.pendingAdds;
        if (groups.isEmpty && adding.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (adding.isNotEmpty) ...[
              EventPanelSection('Being added', key: const ValueKey('ideas-adding')),
              EventPanelCard(
                indent: 0,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                children: [for (final p in adding) _addingRow(p)],
              ),
              const SizedBox(height: 12),
            ],
            for (final g in groups) ...[
              // On a page already titled for its tab ("Add to Plans"), the
              // group is simply Mimi's.
              EventPanelSection(page == null ? ideaGroupTitle(g.key) : 'Ideas from Mimi'),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  g.key == 'memories'
                      ? 'For the Memories page, once it is over – where the photos and thank-yous land.'
                      : 'Ideas from Mimi – add one and she builds it in while you carry on.',
                  style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: tokens.textMuted),
                ),
              ),
              EventPanelCard(
                indent: 0,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                // The top two for Plans (the server spreads its ranking
                // across the event's arc), the top one for Memories.
                children: [for (final a in g.value.take(g.key == 'plans' ? 2 : 1)) _ideaRow(a)],
              ),
              const SizedBox(height: 12),
            ],
          ],
        );
      },
    );
  }

  // Add sits UNDER the words: at 3.1x text a trailing Add takes the width the
  // title needs. The ✕ is a fixed 30 on the right, as on the desk's row.
  Widget _ideaRow(Map<String, dynamic> a) {
    final card = '${a['card'] ?? ''}';
    final icon = '${a['icon'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 28, child: Text(icon.isEmpty ? '✨' : icon, style: const TextStyle(fontSize: MimiType.section))),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${a['title'] ?? 'Something new'}',
                  style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: tokens.text),
                ),
                if ('${a['blurb'] ?? ''}'.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('${a['blurb']}', style: TextStyle(fontSize: MimiType.rowLine, height: 1.3, color: tokens.textMuted)),
                  ),
                const SizedBox(height: 8),
                FilledButton(
                  style: eventPanelPillStyle(tokens, compact: true),
                  onPressed: card.isEmpty
                      ? null
                      : () {
                          onAnswered?.call();
                          svc.acceptAddition(card, door: 'dock');
                        },
                  child: const Text('Add'),
                ),
              ],
            ),
          ),
          // NOT FOR THIS EVENT is the ✕ the desk's idea row wears (pattern 6,
          // UX-AUDIT-13 X5) – it was a text link here, so one idea was drawn
          // two ways.
          EventPanelCircleButton(
            key: ValueKey('idea-decline-$card'),
            tokens: tokens,
            icon: Icons.close,
            size: 30,
            tooltip: 'Not for this event',
            onPressed: card.isEmpty
                ? null
                : () {
                    onAnswered?.call();
                    svc.declineIdea(card);
                  },
          ),
        ],
      ),
    );
  }

  // An idea the host has added: what it is, and that it is on its way. A
  // failure points at the desk, which owns Try again.
  Widget _addingRow(Map<String, dynamic> p) {
    final failed = p['status'] == 'failed';
    final label = (p['label']?.toString().trim().isNotEmpty ?? false) ? '${p['label']}' : 'Something new';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: failed
                ? Icon(Icons.refresh, size: 18, color: tokens.textMuted)
                : const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: tokens.text)),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    failed ? "That didn't work – try it again from Mimi's Desk." : 'Mimi is adding this to your event.',
                    style: TextStyle(fontSize: MimiType.rowLine, color: tokens.textMuted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
