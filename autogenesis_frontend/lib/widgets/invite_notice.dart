import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../auth/auth_state.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import '../ui/auth_screen.dart' deferred as auth;
import 'deferred_screen.dart';
import 'event_panel.dart';
import '../renderer/design_tokens.dart';
import 'mimi_ui.dart';

/// UX-AUDIT-3 H1 — WHOSE INVITATION IS THIS.
///
/// The button in every guest email carries that guest's invitation, and
/// guests forward emails and paste links into group chats. The server binds
/// a link only to an invitation nobody has opened, and tells the app what
/// happened (`svc.inviteNotice`):
///
///  * "bound" – this device just opened Ana's invitation. Almost always it IS
///    Ana, so nothing blocks her: a quiet line says whose it is, with
///    "Not Ana?" for the friend it was forwarded to.
///  * "held" – another device already holds it. The person here is asked:
///    "I'm someone else" (they carry on as themselves) or "I'm Ana", which
///    mails a fresh code to Ana's address – the one proof a forwarded link
///    cannot carry.
///
/// Returns true when the person here became the invitee, so the caller skips
/// the name prompt.
Future<bool> showInviteNotice(BuildContext context, BuildChannelService svc, {DesignTokens? tokens}) async {
  final notice = svc.inviteNotice;
  // Over the event, in the event's own look (walk, Journey 36: the co-host
  // ask drew house sky-blue and the system face over a terracotta page).
  Widget themed(Widget dialog) => tokens == null ? dialog : Theme(data: eventPanelTheme(tokens), child: dialog);
  if (notice == null) return false;
  String? present(Object? v) {
    final s = v?.toString().trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  // The name the host gave them, else the masked address the invitation went
  // to – never "Guest", which is no name to ask about.
  final realName = present(notice['name']);
  final name = realName ?? present(notice['email_hint']) ?? 'someone else';

  // UX-AUDIT-3 M3: the owner asked this person to CO-HOST, and they have no
  // account yet. The host tools need one with the invited address, so the
  // first thing they see is how to take them. The sign-in comes back here
  // with this invitation's code (ReturnTo), and the server makes them a
  // co-host when the address matches.
  if (notice['state'] == 'bound' && notice['cohost'] == true) {
    svc.inviteNotice = null;
    final hint = present(notice['email_hint']);
    await showDialog<void>(
      context: context,
      builder: (c) => themed(AlertDialog(
        title: const Text("You're asked to co-host"),
        content: Text(
          hint != null
              ? 'Sign in to Mimi with $hint and the host tools for this event are yours. You can look around first.'
              : 'Sign in to Mimi with the address this came to, and the host tools for this event are yours.',
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(c).pop();
              await svc.releaseInvite();
            },
            child: const Text('Not me'),
          ),
          TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('Later')),
          FilledButton(
            onPressed: () async {
              Navigator.of(c).pop();
              // The code goes to the invited address without the app ever
              // holding it (walk, Journey 14: Theo had to type the address
              // Mimi had just emailed him).
              final sent = await svc.cohostSignIn();
              if (!context.mounted) return;
              if (sent != null) context.read<AuthState>().adoptAttempt(sent.attemptId, sent.hint);
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DeferredScreen(
                    name: 'auth',
                    load: auth.loadLibrary,
                    builder: (_) => auth.AuthScreen(title: 'Sign in to co-host'),
                  ),
                ),
              );
            },
            child: const Text('Sign in'),
          ),
        ],
      )),
    );
    return true;
  }

  if (notice['state'] == 'bound') {
    svc.inviteNotice = null;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBarCapped(SnackBar(
      duration: const Duration(seconds: 10),
      content: Text(realName != null
          ? "You're invited as $name."
          : 'You opened the invitation sent to $name.'),
      action: SnackBarAction(
        label: realName != null ? 'Not $name?' : 'Not you?',
        onPressed: () async {
          final err = await svc.releaseInvite();
          messenger.showSnackBarCapped(SnackBar(
            content: Text(err ?? "Done – you're here as yourself, and the invitation is still theirs."),
          ));
        },
      ),
    ));
    // A host-named invitee needs no name prompt; one sent unnamed still does.
    return realName != null;
  }

  if (notice['state'] == 'held') {
    final claimed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => themed(_HeldInviteDialog(svc: svc, name: name)),
    );
    svc.inviteNotice = null;
    return claimed == true;
  }

  return false;
}

class _HeldInviteDialog extends StatefulWidget {
  const _HeldInviteDialog({required this.svc, required this.name});

  final BuildChannelService svc;
  final String name;

  @override
  State<_HeldInviteDialog> createState() => _HeldInviteDialogState();
}

class _HeldInviteDialogState extends State<_HeldInviteDialog> {
  final _code = TextEditingController();
  String? _sentTo;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final (hint, err) = await widget.svc.requestRejoinCode();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _sentTo = hint;
      _error = err;
    });
  }

  Future<void> _enterCode() async {
    final code = _code.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the code from the email.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.svc.claimParticipant(code);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: MimiType.rowLine);
    final sent = _sentTo != null;

    return AlertDialog(
      scrollable: true,
      title: Text(sent ? 'Check your email' : 'This invitation was sent to ${widget.name}'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              sent
                  ? 'We sent a new code to $_sentTo. Tap the button in that email, '
                      'or enter the code here.'
                  : "It's already open on another device. If it was passed on to "
                      "you, carry on as yourself – you can still answer.",
              style: muted,
            ),
            if (sent) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _code,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Code'),
                onSubmitted: (_) => _enterCode(),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error, fontSize: MimiType.body)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text("I'm someone else"),
        ),
        FilledButton(
          onPressed: _busy ? null : (sent ? _enterCode : _sendCode),
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(sent ? 'Continue' : (widget.name.contains('@') ? "It's mine" : "I'm ${widget.name}")),
        ),
      ],
    );
  }
}
