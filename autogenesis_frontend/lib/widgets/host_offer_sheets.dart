// lib/widgets/host_offer_sheets.dart
//
// HAND THIS EVENT ON (UX-AUDIT-5 M5, Sep 19 2026).
//
// Recurring events outlive their organizers, and the only way an event used to
// change hands was its owner deleting their account. Now the owner offers it
// to one of its co-hosts from Settings (or by asking Mimi, whose card sends the
// same offer), and the co-host says yes or no inside the event.
//
// Two pages, both in the event panel:
//
//   * HandOverPage       – the owner's: pick a co-host and what you become
//                          afterwards, send the offer; while it waits, say who
//                          it is waiting on and let the owner withdraw it.
//   * HostOfferAnswerPage – the co-host's: what taking it over means, yes or no.
//
// The server (Autogenesis.HostOffers) holds every rule; these pages only ask.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// The owner's page: hand the event to a co-host, or watch the offer wait.
Future<void> showHandOverSheet(
  BuildContext context,
  BuildChannelService svc, {
  DesignTokens? tokens,
}) async {
  if (!context.mounted) return;
  await showEventPanel<void>(
    context: context,
    tokens: tokens,
    builder: (_) => HandOverPage(svc: svc),
  );
}

/// The co-host's page: take the event over, or say no.
Future<void> showHostOfferAnswer(
  BuildContext context,
  BuildChannelService svc, {
  DesignTokens? tokens,
}) async {
  if (!context.mounted || svc.hostOffer?['for_you'] != true) return;
  await showEventPanel<void>(
    context: context,
    tokens: tokens,
    builder: (_) => HostOfferAnswerPage(svc: svc),
  );
}

/// The Settings row's line for whoever the offer concerns, or null.
String? hostOfferSummary(BuildChannelService svc) {
  final o = svc.hostOffer;
  if (o == null) return null;
  return o['for_you'] == true
      ? '${o['from_name'] ?? 'The host'} wants you to take it over'
      : 'Waiting for ${o['to_name'] ?? 'them'} to say yes';
}

DesignTokens _tokens(BuildContext context) =>
    EventPanelScope.maybeOf(context)?.tokens ??
    EventPanel.ambientTokens ??
    DesignTokens.fallback(Theme.of(context).brightness);

String _day(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  if (d == null) return '';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${months[d.month - 1]} ${d.day}';
}

class HandOverPage extends StatefulWidget {
  const HandOverPage({super.key, required this.svc});

  final BuildChannelService svc;

  @override
  State<HandOverPage> createState() => _HandOverPageState();
}

class _HandOverPageState extends State<HandOverPage> {
  List<Map<String, dynamic>>? _cohosts;
  int? _pick;
  String _then = 'cohost';
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.svc.loadHostOffer();
    if (!mounted) return;
    setState(() {
      _failed = r == null;
      final list = r?['candidates'];
      _cohosts = [
        if (list is List)
          for (final c in list)
            if (c is Map && c['user_id'] is int) Map<String, dynamic>.from(c),
      ];
      if (_cohosts!.length == 1) _pick = _cohosts!.first['user_id'] as int;
    });
  }

  Future<void> _send() async {
    final pick = _pick;
    if (_busy || pick == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final err = await widget.svc.offerHost('$pick', _then);
    if (!mounted) return;
    setState(() => _busy = false);
    messenger.showSnackBarCapped(
      SnackBar(content: Text(err ?? "Sent – they're asked inside the event.")),
    );
  }

  Future<void> _withdraw() async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final err = await widget.svc.withdrawHostOffer();
    if (!mounted) return;
    setState(() => _busy = false);
    messenger.showSnackBarCapped(SnackBar(content: Text(err ?? 'Withdrawn – it stays yours.')));
  }

  @override
  Widget build(BuildContext context) {
    final t = _tokens(context);
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final offer = widget.svc.hostOffer;
        final waiting = offer != null && offer['for_you'] != true;
        final cohosts = _cohosts;

        Widget? footer;
        if (waiting) {
          footer = FilledButton(
            style: eventPanelPillStyle(t, house: context.house),
            onPressed: _busy ? null : _withdraw,
            child: const Text('Withdraw the offer'),
          );
        } else if (cohosts != null && cohosts.isNotEmpty) {
          footer = FilledButton(
            style: eventPanelPrimaryStyle(t, house: context.house),
            onPressed: _busy || _pick == null ? null : _send,
            child: Text(_busy ? 'Sending…' : 'Send the offer'),
          );
        }

        return EventPanelPage(
          title: 'Hand it on',
          footer: footer == null
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                  child: SizedBox(width: double.infinity, child: footer),
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: waiting
                ? _waiting(t, offer)
                : cohosts == null
                    ? [
                        if (_failed)
                          Text("Couldn't load your co-hosts – try again.", style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted))
                        else
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 18),
                            child: Center(
                              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                            ),
                          ),
                      ]
                    : cohosts.isEmpty
                        ? _noCohosts(t)
                        : _form(t, cohosts),
          ),
        );
      },
    );
  }

  TextStyle _lead(DesignTokens t) =>
      t.headingStyle('h3').copyWith(fontSize: MimiType.section, fontWeight: FontWeight.w800, color: t.textStrong);

  TextStyle _body(DesignTokens t) => TextStyle(fontSize: MimiType.rowLine, height: 1.4, color: t.textMuted);

  List<Widget> _waiting(DesignTokens t, Map<String, dynamic> offer) {
    final who = '${offer['to_name'] ?? 'Your co-host'}';
    final until = _day(offer['expires_at']?.toString());
    return [
      Text('Waiting for $who', style: _lead(t)),
      const SizedBox(height: 6),
      Text(
        "$who has been asked inside the event. Once they say yes it's theirs"
        "${offer['then'] == 'leave' ? ', and you leave it' : ', and you stay on as a co-host'}."
        "${until.isEmpty ? '' : ' The offer stays open until $until.'}",
        style: _body(t),
      ),
    ];
  }

  List<Widget> _noCohosts(DesignTokens t) => [
        Text('Add a co-host first', style: _lead(t)),
        const SizedBox(height: 6),
        Text(
          'You can hand the event only to someone already running it with you. '
          'Make them a co-host in People, then come back here.',
          style: _body(t),
        ),
      ];

  List<Widget> _form(DesignTokens t, List<Map<String, dynamic>> cohosts) => [
        Text(
          "They're asked first. Once they say yes the event is theirs – the page, the guests, "
          'the rounds and the memories all go with it, and links already sent keep working. '
          'Anything you handed to Mimi switches off, so they decide that for themselves.',
          style: _body(t),
        ),
        const SizedBox(height: 14),
        const EventPanelSection('Who takes it over'),
        EventPanelCard(
          children: [
            for (final c in cohosts)
              _choice(
                t,
                icon: Icons.person_outline,
                title: '${c['name'] ?? 'Someone'}',
                selected: _pick == c['user_id'],
                onTap: () => setState(() => _pick = c['user_id'] as int),
              ),
          ],
        ),
        const SizedBox(height: 14),
        const EventPanelSection('Afterwards, you'),
        EventPanelCard(
          children: [
            _choice(
              t,
              icon: Icons.group_outlined,
              title: 'Stay on as a co-host',
              subtitle: 'You keep helping run it',
              selected: _then == 'cohost',
              onTap: () => setState(() => _then = 'cohost'),
            ),
            _choice(
              t,
              icon: Icons.logout,
              title: 'Leave the event',
              subtitle: "It comes off your events – if it already happened, it stays in your memories",
              selected: _then == 'leave',
              onTap: () => setState(() => _then = 'leave'),
            ),
          ],
        ),
      ];

  Widget _choice(
    DesignTokens t, {
    required IconData icon,
    required String title,
    String? subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) =>
      Semantics(
        selected: selected,
        button: true,
        child: EventPanelRow(
          icon: icon,
          title: title,
          subtitle: subtitle,
          onTap: _busy ? null : onTap,
          trailing: Icon(
            selected ? Icons.check_circle : Icons.circle_outlined,
            size: 22,
            color: selected ? eventPanelInk(t, house: context.house) : t.textFaint,
          ),
        ),
      );
}

class HostOfferAnswerPage extends StatefulWidget {
  const HostOfferAnswerPage({super.key, required this.svc});

  final BuildChannelService svc;

  @override
  State<HostOfferAnswerPage> createState() => _HostOfferAnswerPageState();
}

class _HostOfferAnswerPageState extends State<HostOfferAnswerPage> {
  bool _busy = false;

  Future<void> _answer(bool yes) async {
    if (_busy) return;
    final close = EventPanel.popper(context);
    final messenger = ScaffoldMessenger.of(context);
    final from = '${widget.svc.hostOffer?['from_name'] ?? 'the host'}';
    setState(() => _busy = true);
    final err = await widget.svc.answerHostOffer(yes);
    if (!mounted) return;
    if (err != null) {
      setState(() => _busy = false);
      messenger.showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }
    close();
    // A yes is said by the event screen once the event has reopened with the
    // new role (`hostChanged`), so it is only ever said when it is true.
    if (!yes) messenger.showSnackBarCapped(SnackBar(content: Text('Said no – it stays with $from.')));
  }

  @override
  Widget build(BuildContext context) {
    final t = _tokens(context);
    final o = widget.svc.hostOffer ?? const <String, dynamic>{};
    final from = '${o['from_name'] ?? 'The host'}';
    final title = '${o['title'] ?? ''}'.trim();
    final until = _day(o['expires_at']?.toString());
    final lines = <String>[
      "It becomes yours – the page, the guests, the rounds and the memories. Links already sent keep working.",
      o['then'] == 'leave' ? '$from leaves the event.' : '$from stays on as a co-host.',
      "What $from handed to Mimi is off – you decide what she does.",
      if (until.isNotEmpty) 'The offer stays open until $until.',
    ];

    return EventPanelPage(
      title: 'Take it over?',
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        // A DECISION FOOTER (pattern 6, UX-AUDIT-13 X6): the one main button
        // across the foot, the other answer a link under it – they were a
        // pill and a fill, half and half.
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              style: eventPanelPrimaryStyle(t, house: context.house),
              onPressed: _busy ? null : () => _answer(true),
              child: Text(_busy ? 'One moment…' : 'Take it over'),
            ),
            const SizedBox(height: 4),
            TextButton(
              style: eventPanelLinkStyle(t, house: context.house),
              onPressed: _busy ? null : () => _answer(false),
              child: const Text('No thanks'),
            ),
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title.isEmpty ? '$from wants to hand this event to you' : '$from wants to hand $title to you',
            style: t.headingStyle('h3').copyWith(fontSize: MimiType.section, fontWeight: FontWeight.w800, color: t.textStrong),
          ),
          const SizedBox(height: 12),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2, right: 10),
                    child: Icon(Icons.check, size: 16, color: eventPanelInk(t, house: context.house)),
                  ),
                  Expanded(child: Text(l, style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t.text))),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
