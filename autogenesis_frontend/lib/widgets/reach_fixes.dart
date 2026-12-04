// lib/widgets/reach_fixes.dart
//
// UX-AUDIT-4 M2 and M4 — the People pieces for two ways the host's list was
// wrong without anybody knowing.
//
//   * M2  A MISTYPED ADDRESS. "ana@gmial.com" bounced, and the host saw Ana as
//         invited for ever. Now People shows the row that never arrived with
//         the address in a field – correct it, and what never arrived goes
//         again (`BouncedAddressRow`). The guest whose own address bounced is
//         told on their event (`showBounceNotice`).
//   * M4  A PHONED-IN "YES". "Jones, party of four" could not go on the list
//         without an address or a number. Now: a name, how many, the answer,
//         and a contact only if the host has one (`AddByNameForm`). They count
//         and receive nothing; a contact later sends their invitation
//         (`showAddContactDialog`).
//
// Everything here is inside an event, so it wears the event's colours in the
// house shapes (DESIGN-SYSTEM.md, event_panel.dart). Status red keeps its
// meaning. Product copy: en dashes, "device", "event".

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'text_invites_panel.dart';

DesignTokens _tokens(BuildContext context, DesignTokens? given) =>
    given ??
    EventPanelScope.maybeOf(context)?.tokens ??
    DesignTokens.fallback(Theme.of(context).brightness);

/// What the host filled in on "Add someone by name".
class AddByNameRequest {
  const AddByNameRequest({
    required this.name,
    required this.party,
    required this.answer,
    required this.contact,
  });

  final String name;

  /// Heads, the guest included – "a party of 4" is 4.
  final int party;

  /// going | maybe | no
  final String answer;

  /// An email or a number, or empty.
  final String contact;
}

/// The largest party one entry holds: the guest and ten more (the server's
/// hard cap on plus-ones).
const int kAddByNameMaxParty = 11;

/// UX-AUDIT-4 M4 — "ADD SOMEONE BY NAME". A name, how many, the answer
/// (Going unless the host says otherwise) and, only if the host has one, an
/// email or a number. [onSubmit] returns null when it saved, or the server's
/// words to show under the form.
class AddByNameForm extends StatefulWidget {
  const AddByNameForm({
    super.key,
    required this.onSubmit,
    this.initialName = '',
    this.tokens,
  });

  final Future<String?> Function(AddByNameRequest request) onSubmit;
  final String initialName;
  final DesignTokens? tokens;

  @override
  State<AddByNameForm> createState() => _AddByNameFormState();
}

class _AddByNameFormState extends State<AddByNameForm> {
  late final TextEditingController _name = TextEditingController(text: widget.initialName);
  final TextEditingController _contact = TextEditingController();
  int _party = 1;
  String _answer = 'going';
  bool _busy = false;
  String? _error;

  static const _answers = [('going', 'Going'), ('maybe', 'Maybe'), ('no', "Can't make it")];

  /// The email-or-number field, opened from its "Add …" row.
  bool _contactOpen = false;

  @override
  void dispose() {
    _name.dispose();
    _contact.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Add their name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.onSubmit(
      AddByNameRequest(name: name, party: _party, answer: _answer, contact: _contact.text.trim()),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = _tokens(context, widget.tokens);
    final label = TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: t.textMuted);
    final muted = TextStyle(fontSize: MimiType.rowLine, color: t.textMuted, height: 1.35);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'For a booking someone called in, or a yes in person. They go on the list with your '
          'answer, and count toward the spots.',
          style: muted,
        ),
        const SizedBox(height: 16),
        // Every label sits ABOVE its control, never inside a field: at large
        // text an in-field label truncates to "Email or …".
        Text('Name', style: label),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('add-by-name-name'),
          controller: _name,
          autofocus: widget.initialName.isEmpty,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            hintText: 'The Jones party',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 18),
        Text('How many', style: label),
        const SizedBox(height: 6),
        Row(
          children: [
            EventPanelCircleButton(
              icon: Icons.remove,
              tooltip: 'One fewer',
              tokens: t,
              onPressed: _party > 1 ? () => setState(() => _party--) : null,
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                _party == 1 ? '1 person' : '$_party people',
                key: const ValueKey('add-by-name-party'),
                style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700, color: t.text),
              ),
            ),
            const SizedBox(width: 12),
            EventPanelCircleButton(
              icon: Icons.add,
              tooltip: 'One more',
              tokens: t,
              onPressed: _party < kAddByNameMaxParty ? () => setState(() => _party++) : null,
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text('Their answer', style: label),
        const SizedBox(height: 6),
        // Three short answers: the one switch (pattern 3, UX-AUDIT-13 X2) –
        // it was a chip each.
        MimiSwitch<String>(
          value: _answer,
          expand: true,
          tokens: t,
          onChanged: (v) => setState(() => _answer = v),
          segments: [for (final (value, word) in _answers) MimiSegment(value, word)],
        ),
        const SizedBox(height: 18),
        // OPTIONAL INPUT STAYS CLOSED (pattern 4) behind an "Add …" row until
        // it is wanted – it was an always-open "(optional)" field.
        if (!_contactOpen && _contact.text.trim().isEmpty)
          EventPanelCard(
            tokens: t,
            children: [
              EventPanelRow.add(
                key: const ValueKey('add-by-name-add-contact'),
                tokens: t,
                icon: Icons.alternate_email,
                title: 'Add their email',
                // THE WORDS SAY WHAT HAPPENS (walk, Journey 15): "their
                // invitation goes out" was false for an address the host
                // typed – Mimi emails it only under EmailConsent.
                subtitle: "So they have a way back in – Mimi emails them only if they're on Mimi or at your school or work",
                onTap: () => setState(() => _contactOpen = true),
              ),
            ],
          )
        else ...[
          Text('Email or number', style: label),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('add-by-name-contact'),
            controller: _contact,
            autofocus: _contactOpen,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _busy ? null : _submit(),
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            "Mimi emails only people already on Mimi, or at your school or work. Anyone else is on your list – send them the invitation yourself, with their own link from People.",
            style: muted,
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: context.house.danger, fontSize: MimiType.body)),
        ],
        const SizedBox(height: 18),
        FilledButton(
          key: const ValueKey('add-by-name-submit'),
          onPressed: _busy ? null : _submit,
          style: eventPanelPrimaryStyle(t, height: 44, house: context.house),
          child: _busy
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: t.onAccent),
                )
              : const Text('Add to the list', textAlign: TextAlign.center),
        ),
      ],
    );
  }
}

/// Open "Add someone by name" as a page of the panel it is called from (or
/// its own panel). Returns true when somebody went on the list. A number in
/// the contact field hands the host the text to send from their own device.
Future<bool> showAddByName(
  BuildContext context,
  BuildChannelService svc, {
  String initialName = '',
}) async {
  final added = await showEventPanel<bool>(
    context: context,
    builder: (pageContext) => EventPanelPage(
      title: 'Add someone manually',
      child: AddByNameForm(
        initialName: initialName,
        onSubmit: (req) async {
          // Captured before the await: back one page, or close the panel
          // when this is its first page.
          final leave = EventPanel.popper(pageContext);
          final messenger = ScaffoldMessenger.maybeOf(pageContext);
          final r = await svc.addByName(
            name: req.name,
            party: req.party,
            answer: req.answer,
            contact: req.contact,
          );
          if (r['ok'] != true) return r['message']?.toString() ?? "Couldn't add them – try again.";
          if (!pageContext.mounted) return null;
          final name = r['name']?.toString() ?? req.name;
          if (r['sent'] == 'text' && r['text'] is Map) {
            await showTextInvites(pageContext, [Map<String, dynamic>.from(r['text'] as Map)]);
          } else {
            messenger?.showSnackBarCapped(SnackBar(
              content: Text(r['sent'] == 'invite'
                  ? '$name is on the list – their invitation is on its way.'
                  // EmailConsent (owner, Sep 29 2026): an address a host
                  // typed is emailed only at their school or work.
                  : req.contact.contains('@')
                      ? "$name is on the list. Mimi only emails invitations at your school or work – "
                          "share the event's link with them, or send it from your own email."
                      : '$name is on the list.'),
            ));
          }
          leave(true);
          return null;
        },
      ),
    ),
  );
  return added == true;
}

/// UX-AUDIT-4 M4 — an email or a number, later, for somebody the host added
/// by name. Their invitation goes out the moment it saves. Returns true when
/// it did.
Future<bool> showAddContactDialog(
  BuildContext context,
  BuildChannelService svc, {
  required int id,
  required String name,
}) async {
  final field = TextEditingController();
  String? error;
  var busy = false;
  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        scrollable: true,
        title: Text('How to reach $name'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: field,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email or number', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            const Text('Their invitation goes out when you save it.', style: TextStyle(fontSize: MimiType.rowLine)),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: TextStyle(color: context.house.danger, fontSize: MimiType.body)),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setLocal(() {
                      busy = true;
                      error = null;
                    });
                    final r = await svc.addGuestContact(id, field.text);
                    if (!ctx.mounted) return;
                    if (r['ok'] != true) {
                      setLocal(() {
                        busy = false;
                        error = r['message']?.toString() ?? "Couldn't save that – try again.";
                      });
                      return;
                    }
                    if (r['sent'] == 'text' && r['text'] is Map) {
                      await showTextInvites(ctx, [Map<String, dynamic>.from(r['text'] as Map)]);
                    }
                    if (ctx.mounted) Navigator.pop(ctx, true);
                  },
            child: const Text('Save and invite'),
          ),
        ],
      ),
    ),
  );
  // Not disposed here: the dialog's closing animation can still be drawing
  // the field when this returns.
  return saved == true;
}

/// UX-AUDIT-4 M2 — ONE ADDRESS THAT NEVER ARRIVED, fixed in place. The row
/// says so, the address sits in a field, and the button sends what never
/// arrived to the corrected one. [onResend] returns null when it saved, or
/// the server's words.
///
/// [stage]: "invited" (never opened it) | "joined" (their own RSVP address) |
/// "added" (a contact the host gave).
class BouncedAddressRow extends StatefulWidget {
  const BouncedAddressRow({
    super.key,
    required this.email,
    required this.onResend,
    this.name,
    this.stage = 'invited',
    this.tokens,
  });

  final String? name;
  final String email;
  final String stage;
  final Future<String?> Function(String email) onResend;
  final DesignTokens? tokens;

  @override
  State<BouncedAddressRow> createState() => _BouncedAddressRowState();
}

class _BouncedAddressRowState extends State<BouncedAddressRow> {
  late final TextEditingController _field = TextEditingController(text: widget.email);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.onResend(_field.text.trim());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = _tokens(context, widget.tokens);
    final title = (widget.name ?? '').trim().isEmpty ? widget.email : widget.name!.trim();
    // At large text the dot gives its width to the name, which otherwise
    // breaks mid-word on a narrow device.
    final roomy = MediaQuery.textScalerOf(context).scale(16) <= 32;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (roomy) ...[
                eventPanelIconDot(t, Icons.mail_outline, color: context.house.danger, house: context.house),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700, color: t.text),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Email bounced – check the address',
                      style: TextStyle(fontSize: MimiType.rowLine, color: context.house.danger, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _field,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            enabled: !_busy,
            onSubmitted: (_) => _busy ? null : _send(),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Their email',
              border: OutlineInputBorder(),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(_error!, style: TextStyle(color: context.house.danger, fontSize: MimiType.rowLine)),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : _send,
              style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
              child: _busy
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: t.onAccent),
                    )
                  : Text(widget.stage == 'joined' ? 'Save and resend' : 'Send again'),
            ),
          ),
        ],
      ),
    );
  }
}

/// UX-AUDIT-4 M2 — THE GUEST'S SIDE. The address they gave bounced, so their
/// confirmation and every reminder went nowhere. The next time they open the
/// event it says so at the top – in the host's words for it ("We couldn't
/// reach ana@gmial.com – fix it?") – with the fix one tap away. Nothing is
/// shown when nothing bounced.
void showBounceNotice(BuildContext context, BuildChannelService svc) {
  final notice = svc.contactBounced;
  if (notice == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final email = notice['email']?.toString() ?? '';
  final line = notice['line']?.toString() ?? "We couldn't reach $email – fix it?";

  messenger.showMaterialBanner(
    MaterialBanner(
      key: const ValueKey('bounce-notice'),
      content: Text(line),
      leading: Icon(Icons.mail_outline, color: context.house.danger),
      actions: [
        TextButton(
          onPressed: () => messenger.hideCurrentMaterialBanner(),
          child: const Text('Not now'),
        ),
        TextButton(
          onPressed: () async {
            messenger.hideCurrentMaterialBanner();
            final fixed = await showFixMyEmailDialog(context, svc, email: email);
            if (fixed != null) {
              messenger.showSnackBarCapped(
                SnackBar(content: Text("Thanks – it's $fixed from now on, and your confirmation is on its way.")),
              );
            }
          },
          child: const Text('Fix it'),
        ),
      ],
    ),
  );
}

/// The guest's own address, corrected. Returns the saved address, or null.
Future<String?> showFixMyEmailDialog(
  BuildContext context,
  BuildChannelService svc, {
  required String email,
}) async {
  final field = TextEditingController(text: email);
  String? error;
  var busy = false;
  final saved = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        scrollable: true,
        title: const Text('Your email'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("Mail to this address didn't arrive – check the spelling.", style: TextStyle(fontSize: MimiType.body)),
            const SizedBox(height: 12),
            TextField(
              controller: field,
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, style: TextStyle(color: context.house.danger, fontSize: MimiType.body)),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setLocal(() {
                      busy = true;
                      error = null;
                    });
                    final err = await svc.fixMyEmail(field.text);
                    if (!ctx.mounted) return;
                    if (err != null) {
                      setLocal(() {
                        busy = false;
                        error = err;
                      });
                      return;
                    }
                    Navigator.pop(ctx, field.text.trim());
                  },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  // Not disposed here, as above.
  return saved;
}
