// lib/widgets/host_thread_panel.dart
//
// UX-AUDIT-2 M5 — A GUEST'S PRIVATE LINE TO THE HOST.
//
// One thread per guest per event, between that guest and the event's hosts
// (`Autogenesis.HostMessages` on the server). The same panel both ways: the
// guest's own words and the host's answers, oldest first, and a box to write
// in.
//
// ONLY A GUEST STARTS ONE (owner, Sep 25 2026 – MESSAGES-PLAN). A guest opens
// it from their RSVP card ("Message the host"), from Reply on a one-way
// message in Alerts ([about]), or from their Host tab in Messages, where it
// stands open ([embedded]). A host opens it from Messages → Guests and
// answers – "Message privately" on a guest's row and card, a host writing
// first, is gone: a host reaches people by audience, from the one composer.
//
// Nothing here is seen by any other guest. The host's answer is the host's
// words; when Mimi answered from one of the host's SAVED answers (the
// questions job on Handle it), the hosts see that she did.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
import 'onboarding_dialog.dart';
import 'mimi_ui.dart';

/// Open the thread. [memberKey] is the guest's key when a HOST opens it;
/// a guest opens their own and passes nothing. [entry] is the door a host
/// came by (messages | push), for telemetry. [about] / [aboutText]: the
/// one-way message a guest is replying to from Alerts (its broadcast id and
/// the words they got).
Future<void> showHostThread(
  BuildContext context,
  BuildChannelService svc, {
  String? memberKey,
  String? name,
  String? entry,
  String? about,
  String? aboutText,
}) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => HostThreadPanel(svc: svc, memberKey: memberKey, name: name, entry: entry, about: about, aboutText: aboutText),
  );
}

class HostThreadPanel extends StatefulWidget {
  const HostThreadPanel({
    super.key,
    required this.svc,
    this.memberKey,
    this.name,
    this.entry,
    this.about,
    this.aboutText,
    this.embedded = false,
    this.tokens,
  });

  final BuildChannelService svc;

  /// Set when a host is answering one guest; null for a guest's own thread.
  final String? memberKey;
  final String? name;
  final String? entry;

  /// The one-way message a guest is answering (its broadcast id), and the
  /// words they got – shown above the box until the reply goes.
  final String? about;
  final String? aboutText;

  /// Standing open inside Messages (the guest's Host tab): the thread and
  /// its box, without a panel page of its own.
  final bool embedded;

  /// The event's palette when there is no panel scope to read it from.
  final DesignTokens? tokens;

  bool get asHost => memberKey != null;

  @override
  State<HostThreadPanel> createState() => _HostThreadPanelState();
}

class _HostThreadPanelState extends State<HostThreadPanel> {
  final TextEditingController _box = TextEditingController();
  List<Map<String, dynamic>>? _messages;
  bool _sending = false;
  late String? _about = widget.about;

  @override
  void initState() {
    super.initState();
    widget.svc.hostThreadChanged.addListener(_onChanged);
    _load();
  }

  @override
  void dispose() {
    widget.svc.hostThreadChanged.removeListener(_onChanged);
    _box.dispose();
    super.dispose();
  }

  void _onChanged() {
    final key = widget.svc.hostThreadChanged.value;
    if (key == null) return;
    if (widget.memberKey == null || widget.memberKey == key) _load();
  }

  Future<void> _load() async {
    final msgs = await widget.svc.hostThread(memberKey: widget.memberKey);
    if (!mounted) return;
    setState(() => _messages = msgs ?? const []);
  }

  // GUEST GATES (owner, Sep 25 2026): the prompt was answered and it went.
  void _gatePassed(String need) => widget.svc.trackEvents([
        {
          'event': 'guest_gate_passed',
          'props': {'action': 'private_question', 'need': need},
        },
      ]);

  Future<void> _send() async {
    final text = _box.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    var err = widget.asHost
        ? await widget.svc.hostReply(widget.memberKey!, text, entry: widget.entry)
        : await widget.svc.hostAsk(text, about: _about);
    if (!mounted) return;
    // A link guest writes once they have a name – the chat's rule, asked at
    // the act, on the server's word (WALK-LOG journey 3). The server refuses
    // an unnamed guest, and this panel had no way to add a name: the refusal
    // flashed under the panel and the question stayed in the box.
    //
    // …AND AN EMAIL (owner, Sep 25 2026): the host's answer has to reach them,
    // not wait for them to reopen the event on this device.
    if (!widget.asHost && widget.svc.lastHostSendCode == 'name_required') {
      await OnboardingDialog.show(
        context,
        widget.svc,
        title: "What's your name?",
        subtitle: "So the host knows who's asking, and an email so their answer reaches you.",
        requireEmail: true,
        actionLabel: 'Send',
        skipLabel: 'Not now',
      );
      if (!mounted) return;
      err = await widget.svc.hostAsk(text, about: _about);
      if (!mounted) return;
      if (widget.svc.lastHostSendCode == 'name_required') {
        // They chose not to; the words stay in the box.
        setState(() => _sending = false);
        return;
      }
      if (err == null) _gatePassed('name');
    }
    if (!widget.asHost && widget.svc.lastHostSendCode == 'email_required') {
      await OnboardingDialog.askEmail(
        context,
        widget.svc,
        subtitle: "The host's answer comes to this address. No account needed.",
      );
      if (!mounted) return;
      err = await widget.svc.hostAsk(text, about: _about);
      if (!mounted) return;
      if (widget.svc.lastHostSendCode == 'email_required') {
        setState(() => _sending = false);
        return;
      }
      if (err == null) _gatePassed('email');
    }
    setState(() => _sending = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }
    _box.clear();
    // The message they answered is in the thread now; the next word is an
    // ordinary one.
    setState(() => _about = null);
    _load();
  }

  int get _hosts => (widget.svc.ownHostLine?['hosts'] as num?)?.toInt() ?? 1;

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens ?? EventPanelScope.maybeOf(context)?.tokens;
    final msgs = _messages;
    final who = (widget.name ?? '').trim();
    final title = widget.asHost ? (who.isEmpty ? 'A guest' : who) : (_hosts > 1 ? 'Message the hosts' : 'Message the host');

    // A guest's empty thread says what this is for; a host's says who sees it.
    final empty = widget.asHost
        ? "Only ${who.isEmpty ? 'they' : who} and this event's hosts see this."
        : "Only the ${_hosts > 1 ? 'hosts' : 'host'} see${_hosts > 1 ? '' : 's'} this – ask anything you'd rather not ask in the chat.";

    final quoted = (widget.aboutText ?? '').trim();
    final footer = SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // What they are answering, until the answer goes.
            if (_about != null && quoted.isNotEmpty)
              Container(
                key: const ValueKey('host-thread-about'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                decoration: BoxDecoration(
                  color: t?.surfaceInset,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Replying to “$quoted”',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t?.textMuted),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _box,
                    minLines: 1,
                    maxLines: 5,
                    maxLength: 2000,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: widget.asHost
                          ? 'Your answer'
                          : (_about != null ? 'Your reply' : 'Your question for the ${_hosts > 1 ? 'hosts' : 'host'}'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _sending ? null : _send,
                  child: Text(widget.asHost ? 'Answer' : 'Send'),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    final body = msgs == null
        ? const Center(child: CircularProgressIndicator())
        : msgs.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  empty,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: t?.textMuted, fontSize: MimiType.body, height: 1.4),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                itemCount: msgs.length,
                itemBuilder: (context, i) => _bubble(context, msgs[i], t),
              );

    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [Expanded(child: body), footer],
      );
    }

    return EventPanelPage(title: title, scroll: false, footer: footer, child: body);
  }

  Widget _bubble(BuildContext context, Map<String, dynamic> m, DesignTokens? t) {
    final fromHost = m['from'] == 'host';
    final source = '${m['source'] ?? ''}';
    final named = '${m['name'] ?? ''}'.trim();
    // Mine on the right: the host's answers for a host, the guest's own words
    // for a guest.
    final mine = widget.asHost ? fromHost : !fromHost;
    final label = fromHost
        ? switch (source) {
            // The one-way message the guest replied to, copied in.
            'broadcast' => widget.asHost ? 'Your message to them' : "The host's message",
            // The hosts see when Mimi answered from their saved answers; to
            // the guest it is the host's answer, which is what it is.
            'saved_answer' => widget.asHost ? 'Mimi · from your saved answers' : 'Host',
            _ => 'Host',
          }
        : switch (source) {
            'rsvp_note' => widget.asHost ? '${named.isEmpty ? 'Guest' : named} · with their RSVP' : 'Note with the RSVP',
            'email_reply' => widget.asHost ? '${named.isEmpty ? 'Guest' : named} · by email' : 'By email',
            'alert_reply' => widget.asHost ? '${named.isEmpty ? 'Guest' : named} · replying' : 'You',
            _ => widget.asHost ? (named.isEmpty ? 'Guest' : named) : 'You',
          };

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: BoxDecoration(
            color: mine ? t?.accent.withValues(alpha: 0.14) : t?.surfaceInset,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: t?.textMuted)),
              const SizedBox(height: 2),
              Text('${m['body'] ?? ''}', style: TextStyle(fontSize: MimiType.rowTitle, height: 1.35, color: t?.text)),
            ],
          ),
        ),
      ),
    );
  }
}
