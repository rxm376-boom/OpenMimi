// lib/widgets/send_channels_sheet.dart
//
// SEND-PLAN §1 — HOW SHALL THIS GO OUT?
//
// The channel used to be decided in the contacts picker: a contact with an
// address was emailed, a contact with only a number was handed back to text,
// and the host was never asked. That is the right default and the wrong
// ceiling — a host could not say "text them anyway", and events run from a
// Thursday run club to a wedding to a conference.
//
// A DESTINATION, NEVER A TRANSPORT. The host picks where a message lands; the
// platform picks how it gets there. They never choose between push and a text,
// because they do not know who has the app and MUST NOT BE TOLD — which is why
// the counts below say "on their device" and never split it into free pushes
// and paid texts. That split would identify who has Mimi on a small event, and
// would move when somebody is added, which is the same leak with arithmetic in
// front of it.
//
// The two questions a host actually has are "how many can I reach" and "what
// will this do", and both are answered by a destination count.

import 'package:flutter/material.dart';

import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// What the host chose. `channels` empty is LINK ONLY — an answer, not a
/// cancellation; `null` from the sheet is backing out.
class SendChoice {
  const SendChoice({required this.channels, required this.remember});
  final List<String> channels;
  final bool remember;
}

/// [contacts] are the rows about to be invited, each with any of `email` /
/// `phone`, so the counts are about THIS send rather than the address book.
Future<SendChoice?> pickSendChannels(
  BuildContext context, {
  required List<Map<String, dynamic>> contacts,
  required List<String> initial,
}) {
  // A page of the Invite panel it is asked from, in the event's colours
  // (UX-AUDIT-13): it was a house-coloured bottom sheet over the event.
  return showEventPanel<SendChoice>(
    context: context,
    builder: (_) => _SendChannelsSheet(contacts: contacts, initial: initial),
  );
}

/// How many of [contacts] have something in [field]. Pure, and computed on the
/// device: a host asking "how many of these can I text" must not require the
/// address book to be uploaded to find out.
int countWith(List<Map<String, dynamic>> contacts, String field) => contacts
    .where((c) => '${c[field] ?? ''}'.trim().isNotEmpty)
    .length;

/// How many the chosen destinations would actually reach — the server's
/// `SendChannels.reachable_by/2`, kept in step.
int reachableBy(List<Map<String, dynamic>> contacts, List<String> picked) => contacts
    .where((c) =>
        (picked.contains('email') && '${c['email'] ?? ''}'.trim().isNotEmpty) ||
        (picked.contains('phone') && '${c['phone'] ?? ''}'.trim().isNotEmpty))
    .length;

class _SendChannelsSheet extends StatefulWidget {
  const _SendChannelsSheet({required this.contacts, required this.initial});

  final List<Map<String, dynamic>> contacts;
  final List<String> initial;

  @override
  State<_SendChannelsSheet> createState() => _SendChannelsSheetState();
}

class _SendChannelsSheetState extends State<_SendChannelsSheet> {
  late final Set<String> _picked = {...widget.initial};
  bool _remember = false;

  @override
  Widget build(BuildContext context) {
    final n = widget.contacts.length;
    final byEmail = countWith(widget.contacts, 'email');
    final byPhone = countWith(widget.contacts, 'phone');
    final reach = reachableBy(widget.contacts, _picked.toList());

    final t = EventPanelScope.maybeOf(context)?.tokens;
    final muted = t?.textMuted ?? context.house.muted;
    return EventPanelPage(
      title: 'How shall this go out?',
      // The one main action, across the foot; backing out is the close.
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: FilledButton(
          key: const ValueKey('send-channels-go'),
          style: eventPanelPrimaryStyle(t, house: context.house),
          onPressed: () => EventPanel.popper(context)(
            SendChoice(channels: _picked.toList(), remember: _remember),
          ),
          child: Text(_picked.isEmpty ? 'Just the link' : 'Send'),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            n == 1 ? '1 person selected' : '$n people selected',
            style: roleStyle(TextRole.body, tokens: t, color: muted, house: context.house),
          ),
          const SizedBox(height: 12),
          // Where it lands: a switch each, on the right of its words (they
          // were hand-built rows with the platform's own switch).
          EventPanelCard(
            children: [
              EventPanelSwitchRow(
                key: const ValueKey('send-by-email'),
                icon: Icons.mail_outline,
                title: 'By email',
                // Said BEFORE the tap rather than explained afterwards, which
                // is the discipline the contacts picker already keeps.
                subtitle: byEmail == n ? 'Mimi sends it. All $n have an address.' : 'Mimi sends it. $byEmail of $n have an address.',
                value: _picked.contains('email'),
                onChanged: (v) => setState(() => v ? _picked.add('email') : _picked.remove('email')),
              ),
              EventPanelSwitchRow(
                key: const ValueKey('send-on-device'),
                icon: Icons.smartphone_outlined,
                title: 'On their device',
                // NO APP SPLIT. "12 free pushes, 26 texts" is the one thing
                // this page may not say – see the header.
                subtitle: byPhone == 0
                    ? 'Nobody selected has a number.'
                    : '$byPhone of $n have a number. Whoever needs a text comes back for you to send.',
                value: _picked.contains('phone') && byPhone > 0,
                onChanged: byPhone == 0 ? null : (v) => setState(() => v ? _picked.add('phone') : _picked.remove('phone')),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // LINK ONLY is an answer. Turning both off is a thing a host may want
          // – they are about to paste the link into a group chat – so it gets a
          // sentence rather than a validation error.
          Text(
            _picked.isEmpty
                ? "Nothing will be sent. You'll get the link to share however you like."
                : reach == n
                    ? 'Everyone selected will get it.'
                    : '$reach of $n will get it – the rest have nothing we can reach them on.',
            style: roleStyle(TextRole.caption, tokens: t, color: muted, house: context.house),
          ),
          const SizedBox(height: 14),
          // A standing setting: a switch on its row (pattern 3) – it was a
          // leading checkbox.
          EventPanelCard(
            indent: 0,
            children: [
              EventPanelSwitchRow(
                key: const ValueKey('send-remember'),
                title: 'Do this on my events from now on',
                value: _remember,
                onChanged: (v) => setState(() => _remember = v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}