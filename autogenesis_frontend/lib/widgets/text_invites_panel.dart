// lib/widgets/text_invites_panel.dart
//
// UX-AUDIT-2 M6 — TEXT THE INVITATION FROM YOUR OWN DEVICE.
//
// A contact with only a number could not be invited: there is no SMS provider
// on this platform, and none is needed. The server makes each person a pending
// invitee with their own claim code and hands back the text to send them
// (`Invites.invite_by_text/3`, in the host's words, "invite.text"). This lists
// them; each "Text" opens the device's Messages with that person's number and
// their own link, and the host presses send – from their own number, which is
// the one the guest recognises. Their answer lands on their own row.

import 'package:flutter/material.dart';

import 'package:url_launcher/url_launcher.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';

/// `sms:<number>?body=<text>` with the body percent-encoded by hand: a
/// query encoder writes spaces as "+", which a Messages app shows literally.
String smsInviteUri(String phone, String body) =>
    'sms:${phone.replaceAll(' ', '')}?body=${Uri.encodeComponent(body)}';

Future<void> showTextInvites(BuildContext context, List<Map<String, dynamic>> texts) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => TextInvitesPanel(texts: texts),
  );
}

class TextInvitesPanel extends StatefulWidget {
  const TextInvitesPanel({super.key, required this.texts});

  final List<Map<String, dynamic>> texts;

  @override
  State<TextInvitesPanel> createState() => _TextInvitesPanelState();
}

class _TextInvitesPanelState extends State<TextInvitesPanel> {
  final Set<int> _sent = <int>{};

  Future<void> _text(int i) async {
    final t = widget.texts[i];
    // Our own URI, built from a number the host picked – not a link from
    // content – so it goes straight to the Messages app (`openExternalUrl`
    // refuses every non-web scheme, on purpose, for links it did not build).
    try {
      await launchUrl(Uri.parse(smsInviteUri('${t['phone'] ?? ''}', '${t['text'] ?? ''}')),
          mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (mounted) setState(() => _sent.add(i));
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    final n = widget.texts.length;
    final left = n - _sent.length;

    return EventPanelPage(
      title: 'Text the invitations',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            n == 1
                ? 'Tap Text and your Messages app opens with the invitation and their own link. Press send, and their answer comes back here.'
                : 'Each one opens your Messages app with the invitation and that person\'s own link. Press send in each, and their answers come back here.',
            style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t?.textMuted),
          ),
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
                        Text('${widget.texts[i]['name'] ?? ''}',
                            style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w600, color: t?.text)),
                        Text('${widget.texts[i]['phone'] ?? ''}',
                            style: TextStyle(fontSize: MimiType.rowLine, color: t?.textMuted)),
                      ],
                    ),
                  ),
                  _sent.contains(i)
                      ? TextButton.icon(
                          onPressed: () => _text(i),
                          icon: const Icon(Icons.check, size: 16),
                          label: const Text('Again'),
                        )
                      : FilledButton(onPressed: () => _text(i), child: const Text('Text')),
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
