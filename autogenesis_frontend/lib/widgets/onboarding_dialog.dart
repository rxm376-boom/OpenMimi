import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/build_channel_service.dart';
import 'mimi_ui.dart';
import 'event_panel.dart' show EventPanel, EventPanelPage, EventPanelScope, showEventPanel;
import '../renderer/design_tokens.dart' show DesignTokens;

/// The long-tail onboarding prompt: a guest (no account) names themselves and
/// optionally leaves contact for updates, becoming a first-class member. Shown
/// on apps where identity matters (caller_name in the UI).
///
/// UX rules this dialog enforces:
///   • NEVER a trap — "Just looking" always lets a visitor browse read-only
///     (visible_roles gating already limits what an anonymous guest sees).
///   • Cross-device continuity is a first-class path, both directions: after
///     joining, the claim code is SHOWN (copyable) so the person can rejoin on
///     another device; "Joined on another device?" redeems one here.
class OnboardingDialog extends StatefulWidget {
  final BuildChannelService svc;

  /// App-supplied framing, e.g. "Join the Oakwood HOA".
  final String? title;
  final String? subtitle;

  /// EVENTS (Sep 2026): a "going"/"maybe" RSVP needs a way to REACH the
  /// guest — the countdown arc, the host's chase, a Blast and the rejoin
  /// link all ride email. When true the contact field is "Email", required,
  /// format-checked (never verified). Off, the field is an optional "Email"
  /// – no longer "Email or phone" (owner, Sep 25 2026): SMS is not built,
  /// so a phone number reached nobody.
  final bool requireEmail;

  /// Email-only mode: the guest already has a name (they joined earlier, or
  /// signed the guestbook) and only the email is missing. Skips the name
  /// field and re-sends the known name with the email.
  final bool emailOnly;

  /// THE BUTTON SAYS WHAT HAPPENS (walk, Sep 22). "I'm in" is right for a
  /// Going and for joining; it was also what a guest who tapped Can't, or
  /// who only wanted to post in the chat, was asked to press. Each opener
  /// names its own act ("Send", "Post", "Sign"); the skip likewise.
  final String? actionLabel;
  final String? skipLabel;

  const OnboardingDialog({
    super.key,
    required this.svc,
    this.title,
    this.subtitle,
    this.requireEmail = false,
    this.emailOnly = false,
    this.actionLabel,
    this.skipLabel,
    this.asPanel = false,
    this.panelClosable = true,
    this.onJoined,
  });

  /// Called the moment the guest is named – BEFORE the code step that may
  /// follow – so the answer this ask stands in front of goes now, not when
  /// the sheet is put away (walk, Journey 14: a guest who closed the page on
  /// the code step was never counted).
  final VoidCallback? onJoined;

  /// Drawn as a page of the event's panel rather than a dialog: each step's
  /// title, body and buttons laid into the panel's top row, body and foot.
  final bool asPanel;

  /// False where the dialog was not dismissible (the ask has to be answered).
  final bool panelClosable;

  /// Show it and resolve once the person has joined (before any code step
  /// that follows) or chosen to just look.
  static Future<void> show(
    BuildContext context,
    BuildChannelService svc, {
    String? title,
    String? subtitle,
    bool dismissible = true,
    bool requireEmail = false,
    String? actionLabel,
    String? skipLabel,
  }) {
    // THE EVENT'S OWN PANEL (owner, Oct 1 2026): inside an event a second
    // layer is the event's panel – a tall sheet on a device, the right
    // column when wide – and this ask was a plain dialog in the house's sky
    // blue. Where an event screen has set its panel colours, it opens there;
    // anywhere else it stays a dialog, in the theme of whoever asked.
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final tokens = EventPanel.ambientTokens;
    if (tokens != null) {
      showEventPanel<void>(
        context: context,
        tokens: tokens,
        builder: (_) => OnboardingDialog(
          svc: svc,
          title: title,
          subtitle: subtitle,
          requireEmail: requireEmail,
          actionLabel: actionLabel,
          skipLabel: skipLabel,
          asPanel: true,
          panelClosable: dismissible,
          onJoined: finish,
        ),
      ).whenComplete(finish);
      return done.future;
    }
    final theme = Theme.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: dismissible,
      builder: (_) => Theme(
        data: theme,
        child: OnboardingDialog(
          svc: svc,
          title: title,
          subtitle: subtitle,
          requireEmail: requireEmail,
          actionLabel: actionLabel,
          skipLabel: skipLabel,
          onJoined: finish,
        ),
      ),
    ).whenComplete(finish);
    return done.future;
  }

  /// The email-only ask for an already-named guest (server code
  /// `email_required` on an RSVP). Resolves when saved or dismissed.
  static Future<void> askEmail(
    BuildContext context,
    BuildChannelService svc, {
    String? title,
    String? subtitle,
  }) {
    final tokens = EventPanel.ambientTokens;
    if (tokens != null) {
      return showEventPanel<void>(
        context: context,
        tokens: tokens,
        builder: (_) => OnboardingDialog(
          svc: svc,
          title: title ?? 'Where can the host reach you?',
          subtitle: subtitle,
          requireEmail: true,
          emailOnly: true,
          asPanel: true,
        ),
      );
    }
    final theme = Theme.of(context);
    return showDialog<void>(
      context: context,
      builder: (_) => Theme(
        data: theme,
        child: OnboardingDialog(
          svc: svc,
          title: title ?? 'Where can the host reach you?',
          subtitle: subtitle,
          requireEmail: true,
          emailOnly: true,
        ),
      ),
    );
  }

  @override
  State<OnboardingDialog> createState() => _OnboardingDialogState();
}

// UX-AUDIT-7 M2: `mine` is the step that asks "is this you?" when the address
// somebody typed is already on this event. See _mineDialog.
enum _Phase { join, claim, code, mine }

class _OnboardingDialogState extends State<OnboardingDialog> {
  final _name = TextEditingController();
  final _contact = TextEditingController();
  final _claim = TextEditingController();
  bool _saving = false;
  String? _error;
  _Phase _phase = _Phase.join;

  /// Set after a successful join; shown in the code phase.
  String? _claimCode;
  bool _codeCopied = false;

  // UX-AUDIT-3 L2: a parent at their fifth school event typed their name and
  // email again every time. The last ones given on THIS device are prefilled
  // – kept only on the device, sent nowhere until they tap "I'm in" – with a
  // "Not you?" to clear them for somebody else using it.
  static const _kLastName = 'guest_last_name';
  static const _kLastContact = 'guest_last_contact';
  bool _prefilled = false;

  @override
  void initState() {
    super.initState();
    _loadRemembered();
  }

  Future<void> _loadRemembered() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString(_kLastName) ?? '';
      final contact = prefs.getString(_kLastContact) ?? '';
      if (!mounted || (name.isEmpty && contact.isEmpty)) return;
      // Never over something already typed.
      if (_name.text.isNotEmpty || _contact.text.isNotEmpty) return;
      setState(() {
        if (!widget.emailOnly) _name.text = name;
        _contact.text = contact;
        _prefilled = true;
      });
    } catch (_) {}
  }

  Future<void> _remember(String name, String contact) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (name.isNotEmpty) await prefs.setString(_kLastName, name);
      if (contact.isNotEmpty) await prefs.setString(_kLastContact, contact);
    } catch (_) {}
  }

  Future<void> _forget() async {
    setState(() {
      _name.clear();
      _contact.clear();
      _prefilled = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kLastName);
      await prefs.remove(_kLastContact);
    } catch (_) {}
  }

  @override
  void dispose() {
    _name.dispose();
    _contact.dispose();
    _claim.dispose();
    super.dispose();
  }

  bool get _isEmail => _contact.text.contains('@');

  /// Put the ask away. Opened on its own it is the panel's ROOT page, and a
  /// plain pop took that page off the panel's own stack – the panel stayed
  /// up, blank, and the answer behind it waited (walk, Journeys 12–14).
  /// [EventPanel.popper] goes back a page when there is one under it (asked
  /// from inside another panel) and closes the panel when there is not; as
  /// a dialog it is an ordinary pop.
  void _close() {
    if (widget.asPanel) {
      EventPanel.popper(context)();
    } else {
      Navigator.of(context).pop();
    }
  }

  static final RegExp _emailShape = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  Future<void> _submitJoin({bool anyway = false}) async {
    final name = widget.emailOnly
        ? (widget.svc.callerName ?? '').trim()
        : _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Please enter your name.');
      return;
    }
    final contact = _contact.text.trim();
    if (widget.requireEmail && !_emailShape.hasMatch(contact)) {
      setState(() => _error = contact.isEmpty
          ? 'An email is needed so the host can reach you.'
          : "That doesn't look like an email.");
      return;
    }
    // Optional, but an email when given: a phone number reaches nobody.
    if (contact.isNotEmpty && !_emailShape.hasMatch(contact)) {
      setState(() => _error = "That doesn't look like an email.");
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final code = await widget.svc.setParticipant(
      name,
      email: _isEmail ? contact : null,
      anyway: anyway,
    );
    if (!mounted) return;
    // UX-AUDIT-7 M2: somebody is already here with this address. Three weeks
    // between an RSVP and an event is normal, and a browser forgetting inside
    // that window is normal too – so this is almost always the same person on
    // a second device, and writing a second Ana onto the guest list and the
    // cap without asking is the wrong default. Not an error: a question.
    if (code == null && widget.svc.lastParticipantClaimable != null) {
      setState(() {
        _saving = false;
        _error = null;
        _phase = _Phase.mine;
      });
      return;
    }
    if (code == null) {
      setState(() {
        _saving = false;
        _error = widget.svc.lastParticipantErrorCode == 'invalid_email'
            ? "That doesn't look like an email."
            : (widget.svc.lastParticipantErrorMessage ??
                "Couldn't save – check your connection and try again.");
      });
      return;
    }
    await _remember(widget.emailOnly ? '' : name, contact);
    widget.onJoined?.call();
    if (!mounted) return;
    // Email-only: the person is already joined; the rejoin code is old news.
    if (widget.emailOnly) {
      _close();
      return;
    }
    // Joined. If they left an email, their way back is on its way to their
    // INBOX — a durable place — so skip the screenshot-this ceremony. Only a
    // contact-less guest sees the code screen: it's then genuinely the ONLY
    // copy of their way back.
    //
    // UX-AUDIT M1: and NO "You're in!" here. This dialog stands in front of
    // the answer, not after it — the answer is sent next and may land on a
    // waitlist, wait on the host, or find the event full. What happened is
    // the answer's own message to say, and the email confirms it once it has.
    if (widget.svc.lastRejoinCodeEmailed && _isEmail && contact.isNotEmpty) {
      _close();
      return;
    }
    setState(() {
      _saving = false;
      _claimCode = code;
      _phase = _Phase.code;
    });
  }

  Future<void> _submitClaim() async {
    final code = _claim.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the code you were shown when you joined.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.svc.claimParticipant(code);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    widget.onJoined?.call();
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final step = switch (_phase) {
      _Phase.join => _joinDialog(context),
      _Phase.claim => _claimDialog(context),
      _Phase.code => _codeDialog(context),
      _Phase.mine => _mineDialog(context),
    };
    if (!widget.asPanel || step is! AlertDialog) return step;
    return _panelPage(context, step);
  }

  /// One step as a panel page: the same title, body and buttons.
  Widget _panelPage(BuildContext context, AlertDialog d) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    final actions = d.actions ?? const <Widget>[];
    return EventPanelPage(
      title: '',
      closable: widget.panelClosable,
      titleWidget: d.title == null
          ? null
          : DefaultTextStyle.merge(
              style: roleStyle(TextRole.panelTitle, tokens: t, house: context.house),
              maxLines: 2,
              child: d.title!,
            ),
      footer: actions.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                overflowAlignment: OverflowBarAlignment.end,
                children: actions,
              ),
            ),
      child: d.content ?? const SizedBox.shrink(),
    );
  }

  // UX-AUDIT-7 M2 — "IS THAT YOU?"
  //
  // The address is not proof and is never treated as any: typing somebody
  // else's gets you nothing but an email they will read. So the only door that
  // BINDS this device to the existing guest is the link that goes to the
  // address on record, and the other door – carry on as a new guest – writes
  // the second row exactly as before. Nobody is ever blocked.
  Widget _mineDialog(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final it = widget.svc.lastParticipantClaimable ?? const <String, dynamic>{};
    final who = '${it['name'] ?? 'Someone'}';
    final hint = '${it['email_hint'] ?? 'that address'}';

    return AlertDialog(
      scrollable: true,
      title: Text(_sentHint == null ? "Is that you?" : 'Check your inbox'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _sentHint == null
                  ? "$who is already on this event with that address. If that's you – on another device, or after this one forgot – we'll send your way back in."
                  : "Sent to $_sentHint. Open the link in it and everything you already answered comes with you.",
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error)),
            ],
          ],
        ),
      ),
      actions: _sentHint != null
          ? [
              TextButton(
                onPressed: () => _close(),
                child: const Text('Done'),
              ),
            ]
          : [
              TextButton(
                onPressed: _saving ? null : () => _submitJoin(anyway: true),
                child: const Text("That's not me"),
              ),
              FilledButton(
                onPressed: _saving ? null : _sendMyLink,
                child: Text(_saving ? 'Sending…' : "Yes – send my link"),
              ),
            ],
    );
  }

  // The hint the server gave back once a link has gone out, or null before.
  String? _sentHint;

  Future<void> _sendMyLink() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final (hint, err) = await widget.svc.requestRejoinByEmail(_contact.text.trim());
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = err;
      _sentHint = hint;
    });
  }

  Widget _joinDialog(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      // RENDER-PLAN part 4: the dialog scrolls when it is taller than the
      // screen — at a large font the join step was 348px over and its
      // buttons were off the bottom.
      scrollable: true,
      title: Text(widget.title ?? "What's your name?"),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.subtitle != null) ...[
              Text(widget.subtitle!,
                  style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 16),
            ],
            if (!widget.emailOnly) ...[
              TextField(
                controller: _name,
                autofocus: true,
                // UX-AUDIT-3 L2: the device's own autofill, like the email.
                autofillHints: const [AutofillHints.name],
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Your name',
                  hintText: 'e.g. Sam Rivera',
                ),
                onSubmitted: (_) => _submitJoin(),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _contact,
              autofocus: widget.emailOnly,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              decoration: InputDecoration(
                labelText: widget.requireEmail
                    ? 'Email'
                    : 'Email (optional)',
                hintText: widget.requireEmail
                    ? 'for reminders and updates from the host'
                    : 'so you get updates',
              ),
              onSubmitted: (_) => _submitJoin(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error, fontSize: MimiType.body)),
            ],
            const SizedBox(height: 4),
            if (_prefilled)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _saving ? null : _forget,
                  child: const Text('Not you?'),
                ),
              ),
            if (!widget.emailOnly)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _saving
                      ? null
                      : () => setState(() {
                            _phase = _Phase.claim;
                            _error = null;
                          }),
                  child: const Text('Joined on another device?'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => _close(),
          child: Text(widget.emailOnly ? 'Not now' : (widget.skipLabel ?? 'Just looking')),
        ),
        FilledButton(
          onPressed: _saving ? null : _submitJoin,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(widget.emailOnly ? 'Save' : (widget.actionLabel ?? "I'm in")),
        ),
      ],
    );
  }

  Widget _claimDialog(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      title: const Text('Welcome back'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the code you were shown when you first joined, and this '
              'device picks up where you left off – same name, same answers.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: MimiType.rowLine),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _claim,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Rejoin code',
                hintText: 'e.g. QK7F 2MXA 9BRT 4HNC',
              ),
              onSubmitted: (_) => _submitClaim(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error, fontSize: MimiType.body)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving
              ? null
              : () => setState(() {
                    _phase = _Phase.join;
                    _error = null;
                  }),
          child: const Text('Back'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submitClaim,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Rejoin'),
        ),
      ],
    );
  }

  static String _grouped(String code) => [
        for (var i = 0; i < code.length; i += 4) code.substring(i, i + 4 > code.length ? code.length : i + 4),
      ].join(' ');

  Widget _codeDialog(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final gaveContact = _contact.text.trim().isNotEmpty;
    return AlertDialog(
      scrollable: true,
      title: const Text('One thing to keep'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your code for this event. On another device or browser, it '
              'brings you back as you – same name, same answers.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: MimiType.rowLine),
            ),
            const SizedBox(height: 14),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () async {
                await Clipboard.setData(ClipboardData(text: _claimCode ?? ''));
                if (mounted) setState(() => _codeCopied = true);
              },
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                // The code shrinks to fit on ONE line rather than overflow:
                // at device width a 16-letter code ran under the copy icon,
                // and a code split across lines is easy to copy down wrong.
                child: Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        // READ OUT, NOT JUST COPIED (walk, Journey 14): in the
                        // event's serif an I, an l and a 1 were one shape, and
                        // a guest typed the code back wrong. A fixed-width
                        // face in groups of four – the copy is the bare code.
                        child: Text(
                          _grouped(_claimCode ?? ''),
                          maxLines: 1,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(
                      _codeCopied ? Icons.check : Icons.copy,
                      size: 20,
                      color: _codeCopied ? Colors.green : scheme.outline,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _codeCopied
                  ? 'Copied!'
                  : gaveContact
                      ? 'Tap to copy. It also works from any update we send you.'
                      : 'Tap to copy – screenshot it or jot it down.',
              style: TextStyle(color: scheme.outline, fontSize: MimiType.caption),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => _close(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}


/// A NEW ACCOUNT IS ASKED ITS NAME WHERE IT LANDS (walk, Journey 14). An
/// account made from an event's link went straight back to the event and
/// never met the home's welcome, which is where the name was asked – so the
/// guest list, the menu, the host's emails and every guest's page called her
/// "Mimi user". Asked once, before the first answer that puts the name in
/// front of other people. Resolves to the saved name, or null for "Not now".
Future<String?> askAccountName(BuildContext context, Future<void> Function(String name) save) {
  final tokens = EventPanel.ambientTokens;
  Widget page(BuildContext ctx) => _AccountNameAsk(save: save);
  if (tokens != null) return showEventPanel<String>(context: context, tokens: tokens, builder: page);
  return showDialog<String>(context: context, builder: (ctx) => Dialog(child: page(ctx)));
}

class _AccountNameAsk extends StatefulWidget {
  const _AccountNameAsk({required this.save});

  final Future<void> Function(String name) save;

  @override
  State<_AccountNameAsk> createState() => _AccountNameAskState();
}

class _AccountNameAskState extends State<_AccountNameAsk> {
  final _name = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    try {
      await widget.save(name);
    } catch (_) {}
    if (!mounted) return;
    EventPanel.popper(context)(name);
  }

  @override
  Widget build(BuildContext context) {
    return EventPanelPage(
      title: 'What should people call you?',
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: OverflowBar(
          alignment: MainAxisAlignment.end,
          spacing: 8,
          children: [
            TextButton(onPressed: _saving ? null : () => EventPanel.popper(context)(), child: const Text('Not now')),
            FilledButton(onPressed: _saving ? null : _go, child: Text(_saving ? 'Saving…' : 'Save')),
          ],
        ),
      ),
      child: TextField(
        controller: _name,
        autofocus: true,
        autofillHints: const [AutofillHints.name],
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(labelText: 'Your name', hintText: 'e.g. Priya Nair', helperText: 'The host and the other guests see this.'),
        onSubmitted: (_) => _go(),
      ),
    );
  }
}
