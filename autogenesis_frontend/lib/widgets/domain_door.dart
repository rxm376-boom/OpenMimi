import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import 'mimi_ui.dart';

/// "ANYONE AT LINCOLN.EDU" – THE DOOR (TEAMS-PLAN §1, Sep 29 2026).
///
/// What somebody sees who opened the address of an event open to everyone at
/// a school or workplace, and has not shown they are there yet. Two steps on
/// one screen: the address (and, for somebody with no account, their name),
/// then the 6-digit code that went to it. The code coming back is the proof;
/// the screen then asks its owner to open the event again.
///
/// One widget for both people who reach it:
///
///   * a SIGNED-IN person confirms an address at the domain onto their
///     account ([askName] false) – the same add-an-address code Profile
///     settings uses, so the next such event lets them straight in;
///   * somebody with NO ACCOUNT gives their name and school address and comes
///     in as a guest ([askName] true).
///
/// Under it sits the other way in – Ask to join, or Sign in – because a
/// parent, an alum or a guest speaker is not at the domain and is still
/// somebody the host may want there.
///
/// Platform chrome, not the event's: the person is outside the event.
/// An address or domain that may wrap at its dots (and before its @) rather
/// than in the middle of a word.
String breakableAddress(String s) => s.replaceAll('.', '.\u200B').replaceAll('@', '\u200B@');

class DomainDoorScreen extends StatefulWidget {
  const DomainDoorScreen({
    super.key,
    required this.domain,
    required this.askName,
    required this.sendCode,
    required this.verify,
    this.eventTitle,
    this.otherWayLabel,
    this.otherWayDone,
    this.onOtherWay,
    this.onBack,
    this.initialEmail,
  });

  /// The domain the event opens to ("lincoln.edu").
  final String domain;

  /// Ask for a name too – somebody with no account is a guest the host will
  /// see by it.
  final bool askName;

  /// Mail a code to `email`. Returns the address as it may be shown back
  /// (masked for a guest), or throws with the words to show.
  final Future<String> Function(String name, String email) sendCode;

  /// Check the code. Completes when it was right – the owner then opens the
  /// event again – or throws with the words to show.
  final Future<void> Function(String email, String code) verify;

  final String? eventTitle;

  /// The other way in ("Ask to join", "Sign in instead"), and its settled
  /// words once used ("Request sent").
  final String? otherWayLabel;
  final String? otherWayDone;
  final Future<void> Function()? onOtherWay;

  final VoidCallback? onBack;

  /// Filled in when the address is likely already known.
  final String? initialEmail;

  @override
  State<DomainDoorScreen> createState() => _DomainDoorScreenState();
}

class _DomainDoorScreenState extends State<DomainDoorScreen> {
  final _name = TextEditingController();
  late final _email = TextEditingController(text: widget.initialEmail ?? '');
  final _code = TextEditingController();

  /// Where the code went, once it went.
  String? _sentTo;
  bool _busy = false;
  bool _otherDone = false;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  bool _atDomain(String email) {
    final at = email.trim().toLowerCase().split('@');
    if (at.length != 2 || at[0].isEmpty) return false;
    final d = at[1];
    return d == widget.domain || d.endsWith('.${widget.domain}');
  }

  Future<void> _send() async {
    final email = _email.text.trim();
    final name = _name.text.trim();
    if (_busy) return;
    if (widget.askName && name.isEmpty) {
      setState(() => _problem = "Add your name – it's what the host sees.");
      return;
    }
    if (!_atDomain(email)) {
      setState(() => _problem = 'Use your ${widget.domain} address.');
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final shown = await widget.sendCode(name, email);
      if (!mounted) return;
      setState(() => _sentTo = shown.isEmpty ? email : shown);
    } catch (e) {
      if (!mounted) return;
      setState(() => _problem = _words(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() async {
    final code = _code.text.replaceAll(RegExp(r'\D'), '');
    if (_busy || code.length != 6) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await widget.verify(_email.text.trim(), code);
    } catch (e) {
      if (!mounted) return;
      setState(() => _problem = _words(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _words(Object e) => e.toString().replaceFirst('Exception: ', '');

  InputDecoration _field(String label, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        border: const OutlineInputBorder(),
      );

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    final title = (widget.eventTitle ?? '').trim();
    final sent = _sentTo != null;
    final at = breakableAddress(widget.domain);

    return MimiScreen(
      title: '',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 48),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: MimiIconDot(Icons.school_outlined, size: 56)),
                const SizedBox(height: 16),
                Text(
                  title.isEmpty ? 'This event is for people at $at' : '“$title” is for people at $at',
                  textAlign: TextAlign.center,
                  style: roleStyle(TextRole.section, house: h),
                ),
                const SizedBox(height: 6),
                Text(
                  sent
                      ? 'We sent a code to ${breakableAddress(_sentTo!)}. Enter it here.'
                      : widget.askName
                          ? "Give your name and your $at address. We'll send a code to it, and you're in."
                          : "Confirm your $at address and you're in. It stays on your account, so the next one lets you straight in.",
                  textAlign: TextAlign.center,
                  style: roleStyle(TextRole.body, house: h).copyWith(color: h.muted),
                ),
                const SizedBox(height: 20),
                if (!sent) ...[
                  if (widget.askName) ...[
                    TextField(
                      key: const ValueKey('door-name'),
                      controller: _name,
                      enabled: !_busy,
                      textCapitalization: TextCapitalization.words,
                      autofillHints: const [AutofillHints.name],
                      decoration: _field('Your name'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    key: const ValueKey('door-email'),
                    controller: _email,
                    enabled: !_busy,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    decoration: _field('Your ${widget.domain} address', hint: 'you@${widget.domain}'),
                    onSubmitted: (_) => _send(),
                  ),
                  const SizedBox(height: 16),
                  MimiPrimaryButton(
                    key: const ValueKey('door-send'),
                    label: _busy ? 'Sending…' : 'Send my code',
                    onPressed: _busy ? null : _send,
                  ),
                ] else ...[
                  TextField(
                    key: const ValueKey('door-code'),
                    controller: _code,
                    enabled: !_busy,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    autofillHints: const [AutofillHints.oneTimeCode],
                    maxLength: 7,
                    decoration: _field('6-digit code'),
                    onChanged: (v) {
                      if (v.replaceAll(RegExp(r'\D'), '').length == 6) _check();
                    },
                    onSubmitted: (_) => _check(),
                  ),
                  const SizedBox(height: 8),
                  MimiPrimaryButton(
                    key: const ValueKey('door-check'),
                    label: _busy ? 'Checking…' : 'Open the event',
                    onPressed: _busy ? null : _check,
                  ),
                  const SizedBox(height: 4),
                  MimiLink(
                    key: const ValueKey('door-resend'),
                    label: 'Use another address',
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                              _sentTo = null;
                              _code.clear();
                              _problem = null;
                            }),
                  ),
                ],
                if (_problem != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _problem!,
                    key: const ValueKey('door-problem'),
                    textAlign: TextAlign.center,
                    style: roleStyle(TextRole.caption, house: h).copyWith(color: Theme.of(context).colorScheme.error),
                  ),
                ],
                if (widget.onOtherWay != null && widget.otherWayLabel != null) ...[
                  const SizedBox(height: 28),
                  Text(
                    'Not at $at?',
                    textAlign: TextAlign.center,
                    style: roleStyle(TextRole.caption, house: h).copyWith(color: h.muted),
                  ),
                  const SizedBox(height: 6),
                  Center(
                    child: MimiPill(
                      key: const ValueKey('door-other-way'),
                      label: _otherDone ? (widget.otherWayDone ?? widget.otherWayLabel!) : widget.otherWayLabel!,
                      onPressed: _otherDone
                          ? null
                          : () async {
                              FunnelClient.instance.track('door_other_way', props: {'which': widget.askName ? 'guest' : 'account'});
                              await widget.onOtherWay!();
                              if (mounted && widget.otherWayDone != null) setState(() => _otherDone = true);
                            },
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
