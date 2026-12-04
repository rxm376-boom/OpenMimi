// lib/widgets/past_guests_sheet.dart
//
// UX-AUDIT-6 H1 — "PEOPLE FROM YOUR EVENTS", Invite's own source.
//
// For the hosts Mimi is built for, the next event's crowd is the last event's
// crowd – October's tasting is November's trivia night. Until this the only
// way to bring them was to download one list and upload it again. Now Invite
// lists everyone who has been on the owner's other events and left an address
// (link guests included – the open-house sign-in sheet is exactly the case),
// grouped by event, with Came / Said yes / Waited, plus everybody who follows
// the host. The server re-checks every address against its own list and sends
// through the file import's path: the same rate, the same daily ceiling, and
// nobody who asked to stop hearing from this host.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open the source. Returns the server's tally when something was sent (the
/// caller shows it as it shows a file import's), or null.
Future<Map<String, dynamic>?> showPastGuestsSheet(BuildContext context, BuildChannelService svc) {
  return showEventPanel<Map<String, dynamic>>(
    context: context,
    builder: (_) => _PastGuestsPage(svc: svc),
  );
}

class _PastGuestsPage extends StatefulWidget {
  const _PastGuestsPage({required this.svc});
  final BuildChannelService svc;

  @override
  State<_PastGuestsPage> createState() => _PastGuestsPageState();
}

class _PastGuestsPageState extends State<_PastGuestsPage> {
  bool _loading = true;
  bool _sending = false;
  List<Map<String, dynamic>> _events = const [];
  int _followers = 0;

  /// Which kind of person the host is looking for; null is everyone listed.
  String? _filter;

  /// Picked addresses – shared across events, so somebody at three of them is
  /// one invitation.
  final Set<String> _picked = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.svc.pastGuests();
    if (!mounted) return;
    setState(() {
      _loading = false;
      final ev = r?['events'];
      _events = ev is List ? ev.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
      _followers = r?['followers'] is int ? r!['followers'] as int : 0;
    });
  }

  List<Map<String, dynamic>> _people(Map<String, dynamic> event) {
    final p = event['people'];
    final all = p is List ? p.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];
    return _filter == null ? all : all.where((x) => x[_filter] == true).toList();
  }

  Future<void> _send() async {
    if (_picked.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final r = await widget.svc.invitePastGuests(_picked.toList());
      if (!mounted) return;
      EventPanel.popper(context)(r);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))));
    }
  }

  Future<void> _inviteFollowers() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_followers == 1 ? 'Invite the 1 person who follows you?' : 'Invite the $_followers people who follow you?'),
        content: const Text('Each gets this event\'s invitation, and can stop hearing from you from the bottom of it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Invite them')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _sending = true);
    try {
      final r = await widget.svc.inviteFollowers();
      if (!mounted) return;
      EventPanel.popper(context)(r);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);

    return EventPanelPage(
      title: 'People from your events',
      footer: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _picked.isEmpty ? 'Pick who to invite.' : 'They each get an invitation to accept.',
                  style: TextStyle(fontSize: MimiType.rowLine, height: 1.3, color: t.textMuted),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                style: eventPanelPrimaryStyle(t, house: context.house),
                onPressed: _picked.isEmpty || _sending ? null : _send,
                child: Text(_picked.isEmpty ? 'Invite' : 'Invite ${_picked.length}'),
              ),
            ],
          ),
        ),
      ),
      child: _loading
          ? const Padding(padding: EdgeInsets.only(top: 24), child: Center(child: CircularProgressIndicator()))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_followers > 0) ...[
                  EventPanelCard(
                    children: [
                      EventPanelRow(
                        icon: Icons.favorite_border,
                        title: _followers == 1 ? '1 person follows you' : '$_followers people follow you',
                        subtitle: 'They asked to hear about your next events.',
                        onTap: _sending ? null : _inviteFollowers,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                if (_events.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      'Nobody from your other events left an address yet. People who answer by email, sign up, or follow you will show here.',
                      style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t.textMuted),
                    ),
                  )
                else ...[
                  // WHO TO SHOW: one either/or with four answers – a value row
                  // that opens the list (pattern 3, UX-AUDIT-13 X2). It was a
                  // chip each.
                  EventPanelChoice<String>(
                    rowKey: const ValueKey('past-guests-filter'),
                    question: 'Who to show',
                    value: _filter ?? 'all',
                    options: const [
                      PanelOption('all', 'Everyone'),
                      PanelOption('came', 'Came'),
                      PanelOption('yes', 'Said yes'),
                      PanelOption('waited', 'Waited for a spot'),
                    ],
                    onChanged: (v) => setState(() => _filter = v == 'all' ? null : v),
                  ),
                  for (final e in _events)
                    if (_people(e).isNotEmpty) ...[
                      EventPanelSection(
                        '${e['title'] ?? 'An event'}',
                        trailing: TextButton(
                          style: eventPanelLinkStyle(t, compact: true, house: context.house),
                          onPressed: () => setState(() {
                            final emails = _people(e).map((p) => '${p['email']}').toSet();
                            if (emails.every(_picked.contains)) {
                              _picked.removeAll(emails);
                            } else {
                              _picked.addAll(emails);
                            }
                          }),
                          child: const Text('All'),
                        ),
                      ),
                      EventPanelCard(
                        indent: 0,
                        children: [
                          for (final p in _people(e))
                            CheckboxListTile(
                              dense: true,
                              value: _picked.contains('${p['email']}'),
                              onChanged: (v) => setState(() {
                                final email = '${p['email']}';
                                if (v == true) {
                                  _picked.add(email);
                                } else {
                                  _picked.remove(email);
                                }
                              }),
                              title: Text('${p['name'] ?? p['email']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(_standing(p), style: TextStyle(fontSize: MimiType.caption, color: t.textMuted)),
                            ),
                        ],
                      ),
                    ],
                ],
              ],
            ),
    );
  }

  String _standing(Map<String, dynamic> p) {
    final bits = [
      if (p['came'] == true) 'came',
      if (p['came'] != true && p['yes'] == true) 'said yes',
      if (p['waited'] == true) 'waited for a spot',
    ];
    return bits.isEmpty ? '${p['email']}' : bits.join(' · ');
  }
}
