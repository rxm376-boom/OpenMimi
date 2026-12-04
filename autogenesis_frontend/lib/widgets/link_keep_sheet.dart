// lib/widgets/link_keep_sheet.dart
//
// "N PEOPLE CAME BY THE LINK – KEEP THEM?" (Sep 17 2026)
//
// Going invite-only stops opening the door for people who only took part
// through the link, so the switch is a decision about them. The People sheet's
// "Who can get in" asked it first; every other door that can make an event
// invite-only – Settings, Ask Mimi's card, the edit box – asks the same thing
// with this same page, and the desk's standing row opens it for anyone the
// host has not answered for yet. One page, so no door words it differently.
//
// `door` rides to the server for telemetry only (people_sheet | settings |
// ask_mimi | edit_box | desk_row).

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open the keep-them page as the event panel (or push it onto the one that
/// is showing). [count] is what the door's reply said; the page reads the
/// list itself. Does nothing for a count of 0.
Future<void> showLinkKeepSheet(
  BuildContext context,
  BuildChannelService svc, {
  required int count,
  required String door,
  DesignTokens? tokens,
}) async {
  if (count <= 0 || !context.mounted) return;
  await showEventPanel<void>(
    context: context,
    tokens: tokens,
    builder: (_) => LinkKeepPage(svc: svc, count: count, door: door),
  );
}

/// The count a door's reply carries (`link_participants`), 0 when absent.
int linkParticipantsIn(Map<String, dynamic>? reply) {
  final n = reply?['link_participants'];
  return n is num ? n.toInt() : 0;
}

/// Keep all is the one main action – the likely answer for a host tidying up
/// who can join from now on. Review lists them with a switch each, all on,
/// and Save sends the split. Remove all takes them off (never a ban: they can
/// ask to join again). Closing decides nothing – People still marks them
/// "came by link", and the desk keeps the question.
class LinkKeepPage extends StatefulWidget {
  const LinkKeepPage({
    super.key,
    required this.svc,
    required this.count,
    required this.door,
  });

  final BuildChannelService svc;
  final int count;
  final String door;

  @override
  State<LinkKeepPage> createState() => _LinkKeepPageState();
}

class _LinkKeepPageState extends State<LinkKeepPage> {
  List<Map<String, dynamic>>? _people;
  bool _reviewing = false;
  bool _busy = false;
  final Map<String, bool> _keep = {};

  @override
  void initState() {
    super.initState();
    // The desk row is not the moment of the switch; every other door is.
    widget.svc
        .linkParticipants(
          context: widget.door == 'desk_row' ? null : 'private_switch',
          door: widget.door,
        )
        .then((list) {
      if (!mounted) return;
      setState(() {
        _people = list ?? const [];
        for (final p in _people!) {
          _keep['${p['key']}'] = true;
        }
      });
    });
  }

  Future<void> _decide({String? all}) async {
    if (_busy) return;
    final back = EventPanel.popper(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final kept = [for (final e in _keep.entries) if (e.value) e.key];
    final removed = [for (final e in _keep.entries) if (!e.value) e.key];
    final res = await widget.svc.resolveLinkParticipants(
      all: all,
      keep: kept,
      remove: removed,
      door: widget.door,
    );
    if (!mounted) return;
    if (res == null) {
      setState(() => _busy = false);
      messenger.showSnackBarCapped(
        const SnackBar(
          content: Text("Couldn't save that – try again."),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    back();
    final k = res['kept'] is int ? res['kept'] as int : 0;
    final r = res['removed'] is int ? res['removed'] as int : 0;
    messenger.showSnackBarCapped(
      SnackBar(
        content: Text([
          if (k > 0) 'Kept $k',
          if (r > 0) 'Removed $r',
          if (k == 0 && r == 0) 'Nothing changed',
        ].join(' · ')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ??
        EventPanel.ambientTokens ??
        DesignTokens.fallback(Theme.of(context).brightness);
    final people = _people;
    final n = people?.length ?? widget.count;
    final noun = n == 1 ? 'person' : 'people';

    return EventPanelPage(
      title: 'Came by the link',
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: _reviewing
            ? FilledButton(
                style: eventPanelPrimaryStyle(t, house: context.house),
                onPressed: _busy || people == null ? null : () => _decide(),
                child: const Text('Save'),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton(
                    style: eventPanelPrimaryStyle(t, house: context.house),
                    onPressed: _busy ? null : () => _decide(all: 'keep'),
                    child: const Text('Keep all'),
                  ),
                  const SizedBox(height: 4),
                  // The other answers are links under the one main button
                  // (pattern 6) – they were a pill and a red fill, half and
                  // half. Remove all is a link in the one danger red, the
                  // house's shape for a destructive line inside a larger page.
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      TextButton(
                        key: const ValueKey('link-keep-review'),
                        style: eventPanelLinkStyle(t, house: context.house),
                        onPressed: _busy || people == null || people.isEmpty
                            ? null
                            : () => setState(() => _reviewing = true),
                        child: const Text('Review one by one'),
                      ),
                      TextButton(
                        key: const ValueKey('link-keep-remove-all'),
                        style: eventPanelLinkStyle(t, house: context.house).copyWith(
                          foregroundColor: WidgetStatePropertyAll(context.house.danger),
                        ),
                        onPressed: _busy ? null : () => _decide(all: 'remove'),
                        child: const Text('Remove all'),
                      ),
                    ],
                  ),
                ],
              ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$n $noun came by the link – keep them?',
            style: t.headingStyle('h3').copyWith(
                  fontSize: MimiType.section,
                  fontWeight: FontWeight.w800,
                  color: t.textStrong,
                ),
          ),
          const SizedBox(height: 6),
          Text(
            'They took part while anyone with the link could get in. '
            'Keep them and they stay on the event. Remove them and they '
            'come off it – they can still ask to join.',
            style: TextStyle(fontSize: MimiType.rowLine, height: 1.4, color: t.textMuted),
          ),
          const SizedBox(height: 16),
          if (people == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (people.isEmpty)
            // Somebody else answered already (a co-host, another device).
            Text(
              'Nobody is waiting on this any more.',
              style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
            )
          else
            EventPanelCard(
              children: [
                for (final p in people)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                    child: Row(
                      children: [
                        eventPanelIconDot(
                          t,
                          p['kind'] == 'participant'
                              ? Icons.person_outline
                              : Icons.account_circle_outlined, house: context.house,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${p['name'] ?? 'Guest'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: MimiType.rowTitle,
                                  fontWeight: FontWeight.w700,
                                  color: t.text,
                                ),
                              ),
                              if (_reviewing)
                                Text(
                                  _keep['${p['key']}'] == false ? 'Remove' : 'Keep',
                                  style: TextStyle(
                                    fontSize: MimiType.rowLine,
                                    color: _keep['${p['key']}'] == false
                                        ? context.house.danger
                                        : t.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (_reviewing)
                          // The house switch in the event's colours, as
                          // EventPanelSwitchRow draws it.
                          MimiToggle(
                            value: _keep['${p['key']}'] != false,
                            tokens: t,
                            onChanged: _busy
                                ? null
                                : (v) => setState(() => _keep['${p['key']}'] = v),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
