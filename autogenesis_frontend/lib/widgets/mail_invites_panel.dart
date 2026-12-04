// lib/widgets/mail_invites_panel.dart
//
// SEND-PLAN §4 — MAIL THE INVITATION FROM YOUR OWN ADDRESS.
//
// The twin of text_invites_panel.dart, and it exists for the opposite reason.
// Mimi sends every event email from her own domain wearing the host's name, and
// sending FROM the host's own mailbox was considered and rejected (UX-AUDIT M2):
// connecting a mailbox only works for hosts whose address is not a custom
// domain, and deliverability and domain reputation are the platform's job.
//
// What that left out is that the host can send it themselves, if we just hand
// them the words. The server makes each person a pending invitee with their own
// claim code and hands back the subject and body (`Invites.invite_by_mail/3`,
// in the host's words, "invite.text"). Each "Mail" opens whatever client they
// already use, with that person's address and their own link. Their own address
// is on the From line, which is the point.
//
// ONE AT A TIME, on purpose. A single mailto with thirty recipients would put
// every guest's address in front of every other guest, and there would be one
// link for all of them instead of each person's own – which is what makes their
// answer land on their own row.

import 'package:flutter/material.dart';

import 'package:url_launcher/url_launcher.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';

/// `mailto:<address>?subject=<>&body=<>`, percent-encoded by hand for the same
/// reason the SMS one is: a query encoder writes spaces as "+", which a mail
/// client shows literally.
String mailInviteUri(String email, String subject, String body) =>
    'mailto:${email.trim()}'
    '?subject=${Uri.encodeComponent(subject)}'
    '&body=${Uri.encodeComponent(body)}';

Future<void> showMailInvites(BuildContext context, List<Map<String, dynamic>> mails) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => MailInvitesPanel(mails: mails),
  );
}

class MailInvitesPanel extends StatefulWidget {
  const MailInvitesPanel({super.key, required this.mails});

  final List<Map<String, dynamic>> mails;

  @override
  State<MailInvitesPanel> createState() => _MailInvitesPanelState();
}

class _MailInvitesPanelState extends State<MailInvitesPanel> {
  final Set<int> _sent = <int>{};

  Future<void> _mail(int i) async {
    final m = widget.mails[i];
    // Our own URI, built from an address the host picked – not a link from
    // content – so it goes straight to the mail client.
    try {
      await launchUrl(
        Uri.parse(mailInviteUri('${m['email'] ?? ''}', '${m['subject'] ?? ''}', '${m['body'] ?? ''}')),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (mounted) setState(() => _sent.add(i));
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    final n = widget.mails.length;
    final left = n - _sent.length;

    return EventPanelPage(
      title: 'Mail the invitations',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            n == 1
                ? 'Tap Mail and your email app opens with the invitation and their own link. Press send, and their answer comes back here.'
                : 'Each one opens your email app with the invitation and that person\'s own link. Press send in each, and their answers come back here.',
            style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t?.textMuted),
          ),
          const SizedBox(height: 10),
          // SEND-PLAN §4: said BEFORE the tap, not discovered later from a desk
          // that has gone quiet. A host-sent message has no delivery row, so
          // nothing can say who opened it or whether an address is dead.
          _notTracked(t, 'Sent from your own email, so Mimi can\'t tell you who opened these.'),
          const SizedBox(height: 16),
          for (var i = 0; i < n; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${widget.mails[i]['name'] ?? ''}',
                            style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w600, color: t?.text)),
                        Text('${widget.mails[i]['email'] ?? ''}',
                            style: TextStyle(fontSize: MimiType.rowLine, color: t?.textMuted)),
                      ],
                    ),
                  ),
                  _sent.contains(i)
                      ? TextButton.icon(
                          onPressed: () => _mail(i),
                          icon: const Icon(Icons.check, size: 16),
                          label: const Text('Again'),
                        )
                      : FilledButton(onPressed: () => _mail(i), child: const Text('Mail')),
                ],
              ),
            ),
          if (n > 0) ...[
            const SizedBox(height: 8),
            Text(
              left == 0 ? 'All sent – nice.' : '$left to go',
              style: TextStyle(fontSize: MimiType.rowLine, color: t?.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

/// The one line every host-sent hand-off owes the host (SEND-PLAN §4). Shared
/// so the texted and mailed panels cannot come to say it differently.
Widget notTrackedLine(dynamic tokens, String text) => _notTracked(tokens, text);

Widget _notTracked(dynamic t, String text) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 15, color: t?.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t?.textMuted)),
        ),
      ],
    );
