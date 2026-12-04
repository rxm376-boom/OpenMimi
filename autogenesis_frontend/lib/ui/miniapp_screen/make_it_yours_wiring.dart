part of '../miniapp_screen.dart';

// MAKE IT YOURS – the pages only the event screen can fill (ONE-PANEL-PLAN).
//
// The panel and its general pieces live in widgets/make_it_yours/; the
// screen's own wiring (open, Save, the way out, each row's page) is in the
// screen's State beside `_openEditMode`. What is here needs the screen's
// reach: the Details side (the settings summary with the event's name first,
// written through the screen's held door), the Hosts rows at the foot of Who,
// and the event's inner screens as chips.
//
// This file WAS edit_mode_bar.dart – the edit bar with its Manual/Ask switch,
// its undo and redo, its ••• menu (Colors & fonts, Point at a problem, Edit
// history) and its composer. The panel replaced all of it: the composer is
// the Ask box (widgets/make_it_yours/ask_box.dart), Colors & fonts is the
// Look page, undo · redo · history are one button, and Point at a problem
// has no door (its plumbing stays in the screen).

/// Open one of the facts Settings has no page for (the name, the co-hosts
/// Mimi read) in the editor it always had, and write the answer (held for
/// Save).
Future<void> _openOwnFact(
  BuildContext context, {
  required BuildChannelService svc,
  required Map<String, dynamic> fact,
  required List<Map<String, dynamic>> facts,
  required bool allowShapeChange,
  required UserChannelService places,
  required Future<void> Function(String key, FactEdit edit) onEdit,
}) async {
  final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
  final edit = await openFactEditor(
    context,
    fact,
    facts: facts,
    allowShapeChange: allowShapeChange,
    loadShapeOptions: svc.shapeOptions,
    places: places,
    searchPlaces: svc.searchPlaces,
    // Inside the event: the name and co-hosts open as pages of this
    // panel, not sheets of their own.
    tokens: t,
  );
  if (edit != null) await onEdit('${fact['key']}', edit);
}

/// MAKE IT YOURS' DETAILS SIDE (owner, Sep 29 2026): the event's settings
/// summary, drawn on the first screen – the name, When, Where, Who and
/// Memories, then the bigger changes as a quiet line. Details and Event
/// settings used to be two lists opening the same When, Where and Who pages,
/// each with its own line under them; this is the one list. What was only on
/// Details comes with it: the event's name and Mimi's one suggestion as its
/// first rows. The co-hosts Mimi read moved to the foot of Who
/// ([_HostsInWho]). Everything that changes the event page waits for Save.
class _PanelDetails extends StatelessWidget {
  const _PanelDetails({
    required this.svc,
    required this.facts,
    required this.ownerChips,
    required this.busyKey,
    required this.allowShapeChange,
    required this.onEdit,
    required this.places,
  });

  final BuildChannelService svc;

  /// The desk's table, read off the event as the unsaved changes leave it.
  final List<Map<String, dynamic>> Function() facts;

  /// The chips' door (`set_build_facts`) – every host's since Oct 2 2026; a
  /// guest never sees the panel.
  final bool ownerChips;

  final String? Function() busyKey;
  final bool allowShapeChange;
  final Future<void> Function(String key, FactEdit edit) onEdit;
  final UserChannelService places;

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final list = ownerChips ? facts() : const <Map<String, dynamic>>[];
        final busy = busyKey();

        // The facts Settings has no page for – the name – keep the editor
        // they always had. The co-hosts are Who's, at its foot.
        final own = [
          for (final f in list)
            if (eventSettingsSectionForFact('${f['key']}') == null && f['key'] != 'cohosts') f,
        ];
        final suggestions = [for (final f in list) if (f['suggest'] is Map) f];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (list.isNotEmpty) ...[
              Text(
                'Tap anything to add or fix it – guests see it once you save.',
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t.textMuted),
              ),
              const SizedBox(height: 10),
            ],
            eventSettingsSummary(
              svc,
              places: places,
              leading: [
                for (final f in own)
                  EventPanelRow(
                    key: ValueKey('details-${f['key']}'),
                    icon: switch ('${f['key']}') {
                      'name' => Icons.title_rounded,
                      _ => Icons.edit_outlined,
                    },
                    title: '${f['name'] ?? f['key']}',
                    subtitle: f['value'] != null ? '${f['label'] ?? ''}' : '${f['prompt'] ?? ''}',
                    subtitleColor: f['value'] == null && f['optional'] != true ? context.house.headsUp : null,
                    onTap: busy == '${f['key']}'
                        ? null
                        : () => _openOwnFact(
                              context,
                              svc: svc,
                              fact: f,
                              facts: list,
                              allowShapeChange: allowShapeChange,
                              places: places,
                              onEdit: onEdit,
                            ),
                  ),
                // THE ONE SUGGESTION (owner, Sep 26 2026): the sentence could
                // have meant two of the host's saved places, so neither was
                // written – the likelier is offered here, one tap to use.
                for (final f in suggestions)
                  if ((f['suggest'] as Map)['id'] is int)
                    EventPanelRow(
                      key: ValueKey('place-suggestion-${(f['suggest'] as Map)['id']}'),
                      icon: Icons.bookmark_outline,
                      title: 'Use ${(f['suggest'] as Map)['name']}',
                      subtitle: 'One of your places – Mimi thinks this is the one you meant',
                      onTap: busy == '${f['key']}'
                          ? null
                          : () => onEdit('${f['key']}', FactEdit(placeId: (f['suggest'] as Map)['id'] as int, placeHow: 'suggested', placeVote: false)),
                    ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// HOSTS, AT THE FOOT OF WHO (owner, Sep 29 2026: "bury it on this UI").
/// People is where co-hosts are added and seen – its Guests half opens from
/// here – and the co-hosts Mimi read from the sentence, waiting for their
/// invitation, keep the editor they had on Details.
class _HostsInWho extends StatelessWidget {
  const _HostsInWho({
    required this.svc,
    required this.facts,
    required this.busyKey,
    required this.allowShapeChange,
    required this.onEdit,
    required this.places,
    required this.onPeople,
  });

  final BuildChannelService svc;
  final List<Map<String, dynamic>> facts;
  final String? Function() busyKey;
  final bool allowShapeChange;
  final Future<void> Function(String key, FactEdit edit) onEdit;
  final UserChannelService places;
  final VoidCallback onPeople;

  @override
  Widget build(BuildContext context) {
    final busy = busyKey();
    final read = [for (final f in facts) if (f['key'] == 'cohosts') f];
    return EventPanelCard(
      children: [
        for (final f in read)
          EventPanelRow(
            key: const ValueKey('who-cohosts-read'),
            icon: Icons.group_add_outlined,
            title: '${f['name'] ?? 'Co-hosts'}',
            subtitle: f['value'] != null ? '${f['label'] ?? ''}' : '${f['prompt'] ?? ''}',
            onTap: busy == '${f['key']}'
                ? null
                : () => _openOwnFact(
                      context,
                      svc: svc,
                      fact: f,
                      facts: facts,
                      allowShapeChange: allowShapeChange,
                      places: places,
                      onEdit: onEdit,
                    ),
          ),
        EventPanelRow(
          key: const ValueKey('who-hosts-people'),
          icon: Icons.person_add_alt,
          title: 'Co-hosts',
          subtitle: 'Add or change them in People',
          onTap: onPeople,
        ),
      ],
    );
  }
}

/// THE EVENT'S INNER SCREENS, as chips on the panel's first screen – on a
/// device, where the panel holds the bottom edge the event's own tabs use,
/// so the screens a button opens stay reachable while editing. (Edit mode's
/// screen switcher, moved.) The two PAGES are not here – they are the Plans /
/// Memories tabs – and the page's own chip reads "The page".
class _PanelScreens extends StatelessWidget {
  const _PanelScreens({required this.svc, this.audience});

  final BuildChannelService svc;
  final String? audience;

  @override
  Widget build(BuildContext context) {
    final ast = svc.resolveSurface(svc.ast, audience: audience);
    final screens = ast?['screens'];
    if (screens is! Map || screens.keys.where((k) => '$k' != kMemoriesScreen).length < 2) {
      return const SizedBox.shrink();
    }

    // A screen reads as its own title, else its key made readable – "home"
    // and "manage" were shown to hosts as the tree spells them (Sep 23 2026).
    String label(String key) {
      if (key == '${ast?['initial_screen'] ?? ''}') return 'The page';
      final screen = screens[key];
      final title = screen is Map ? '${screen['title'] ?? ''}'.trim() : '';
      if (title.isNotEmpty && !title.startsWith(r'$')) return title;
      final words = key.replaceAll('_', ' ').replaceAll('-', ' ').trim();
      return words.isEmpty ? key : words[0].toUpperCase() + words.substring(1);
    }

    final items = [
      for (final k in screens.keys)
        if ('$k' != kMemoriesScreen) MapEntry('$k', label('$k')),
    ];

    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final curRaw = svc.currentScreen ?? '';
        final cur = curRaw.isEmpty ? '${ast?['initial_screen'] ?? items.first.key}' : curRaw;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            const EventPanelSection('Screens'),
            // Which screen shows is one either/or: the one choice control
            // (pattern 3, UX-AUDIT-13 X2) – the switch for two or three short
            // names, a value row that opens the list for more. It was a chip
            // each.
            EventPanelChoice<String>(
              rowKey: const ValueKey('panel-screens'),
              question: 'Which screen',
              value: cur,
              options: [for (final e in items) PanelOption(e.key, e.value, key: ValueKey('panel-screen-${e.key}'))],
              onChanged: svc.goToScreen,
            ),
          ],
        );
      },
    );
  }
}
