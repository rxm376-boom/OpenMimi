// lib/ui/alerts_compose_screen.dart
//
// "MESSAGE PEOPLE" – THE ONE COMPOSER FOR A ONE-WAY MESSAGE (MESSAGES-PLAN,
// owner Sep 25 2026). Hosts only. It goes to an AUDIENCE – never to people
// picked by name ("that's how we keep this an events platform and not a
// CRM") – reaches each person in their Alerts (push with the app), by email
// only where Mimi may email (their own address, or a host's school or
// workplace – EmailConsent, Sep 29 2026), and never appears in the chat. Text
// messages are shown, greyed, as coming soon.
//
// EVERY DOOR OPENS THIS ONE: the megaphone on the desk's header, a desk row
// ("Nudge the 5", "Ask the 3 again"), a proposal from Mimi, a reminder
// nudge, "Start next round". The desk's own nudge sheet was a second
// composer with a second audience list, and is gone.
//
// THE HOST'S AUDIENCES are few on purpose ("too many options"): Everyone;
// Going, Maybe and Haven't answered, always, with their counts; the Waitlist
// while somebody waits; Haven't voted while a vote the platform runs is
// open. A row or Mimi may open it on an audience of their own (Coming,
// Haven't paid, Haven't said since the move …) – it is shown then, and only
// then: the platform may target where the host does not do it so easily.
//
// NO DRAFT FROM A MODEL. It opens empty, or with the words a row or Mimi
// brought (a row's are the host's own saved wording). What went out is read
// back on the desk under Done, with who sent it – there is no separate
// "What you've sent" here.
//
// The roster is server-owned, so this is a platform surface, not an app
// action (the AST no longer exposes notify_all). It calls the host-gated
// build-channel handlers `broadcast_notification` / `schedule_message`.
//
// Opens in the event panel, in the event's own palette.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import '../snackbar_ext.dart';
import '../widgets/delivery_channels.dart';
import '../widgets/event_panel.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/house_palette.dart';

/// Open "Message people". `initialMessage` prefills it (a row's words, a
/// reminder nudge, the round rollover's line); `suggested` tags the send for
/// the funnel. `initialAudience` opens it on an audience – the host's own or
/// one a row or Mimi chose. `door` says who opened it (desk | row | mimi |
/// reminder | next_round | people), for the funnel. A row passes its own
/// `title` ("Nudge the 5"), the `items` it is about (names, shown under it)
/// and `reach` when the RSVP counts cannot say how many the audience is.
/// `writtenBy` is "mimi" when the words were Mimi's, so they are stamped as
/// hers.
Future<void> showAlertsComposeDialog(
  BuildContext context,
  BuildChannelService svc, {
  String? initialMessage,
  String? initialAudience,
  bool suggested = false,
  String door = 'desk',
  String? title,
  List<String> items = const [],
  int? reach,
  String? writtenBy,
  DesignTokens? tokens,
}) {
  return showEventPanel<void>(
    context: context,
    // The event's palette: the door's own when it has one, else the panel's
    // ambient one (the event screen sets it).
    tokens: tokens,
    barrierLabel: 'Blast',
    builder: (_) => _AlertsComposeDialog(
      svc: svc,
      initialMessage: initialMessage,
      initialAudience: initialAudience,
      suggested: suggested,
      door: door,
      title: title,
      items: items,
      reach: reach,
      writtenBy: writtenBy,
    ),
  );
}

/// Owner, Sep 19 2026: the platform picks how a message reaches each person.
const bool _kHostPicksChannels = false;

/// The audiences the host picks from, in order. Everything else is only ever
/// the audience a row or Mimi opened the composer on.
const _hostAudiences = ['all', 'going', 'maybe', 'not_responded', 'waitlist', 'not_voted'];

/// Every audience's chip, by the server's name for it.
const _audienceLabels = {
  'all': 'Everyone',
  'going': 'Going',
  'maybe': 'Maybe',
  'not_responded': "Haven't answered",
  'waitlist': 'Waitlist',
  'not_voted': "Haven't voted",
  // Only when a row or Mimi opens the composer on one.
  'not_voted_place': "Haven't voted on the place",
  'coming': 'Coming',
  'unpaid': "Haven't paid",
  'unconfirmed': "Haven't said since the move",
  'no': "Can't make it",
  'came': 'People who came',
  'members': 'People with Mimi',
  'guests': 'Guests who came by the link',
};

const _audienceIcons = {
  'all': Icons.groups_outlined,
  'going': Icons.check_circle_outline,
  'maybe': Icons.help_outline,
  'not_responded': Icons.hourglass_empty,
  'waitlist': Icons.event_seat_outlined,
  'not_voted': Icons.how_to_vote_outlined,
  'not_voted_place': Icons.place_outlined,
  'coming': Icons.group_outlined,
  'unpaid': Icons.account_balance_wallet_outlined,
  'unconfirmed': Icons.update,
  'no': Icons.event_busy_outlined,
  'came': Icons.celebration_outlined,
  'members': Icons.badge_outlined,
  'guests': Icons.link_outlined,
};

class _AlertsComposeDialog extends StatefulWidget {
  const _AlertsComposeDialog({
    required this.svc,
    this.initialMessage,
    this.initialAudience,
    this.suggested = false,
    this.door = 'desk',
    this.title,
    this.items = const [],
    this.reach,
    this.writtenBy,
  });

  final BuildChannelService svc;
  final String? initialMessage;
  final String? initialAudience;
  final bool suggested;
  final String door;
  final String? title;
  final List<String> items;
  final int? reach;
  final String? writtenBy;

  @override
  State<_AlertsComposeDialog> createState() => _AlertsComposeDialogState();
}

class _AlertsComposeDialogState extends State<_AlertsComposeDialog> {
  final _messageCtrl = TextEditingController();
  final _subjectCtrl = TextEditingController();

  /// The audience, by the server's name ('all' = everyone). Null until the
  /// host picks one when the composer was opened on an audience it cannot
  /// name – a "please pay" note must never fall back to everyone.
  String? _scope = 'all';

  /// An audience a row or Mimi opened the composer on that is not on the
  /// host's own list – shown as a chip of its own, beside theirs.
  String? _extra;

  // In-app is always on for account members. A BLAST defaults push ON — the
  // point of it is reaching people who are not looking at the event right
  // now (guests without accounts always get their email regardless).
  bool _email = false;
  bool _push = true;

  bool _sending = false;

  /// Who this audience reaches (`blast_reach`): `{people, app, email, none, domains}`,
  /// or null until the server says.
  Map<String, dynamic>? _reach;

  /// The words as they arrived, so a send can say whether Mimi's still are.
  late final String _seed = (widget.initialMessage ?? '').trim();

  @override
  void initState() {
    super.initState();
    FunnelClient.instance.screen('alerts_compose');
    if (widget.initialMessage != null) {
      _messageCtrl.text = widget.initialMessage!;
    }
    final a = widget.initialAudience;
    if (a != null) {
      final key = a == 'everyone' ? 'all' : a;
      if (_hostAudiences.contains(key)) {
        _scope = key;
      } else if (_audienceLabels.containsKey(key)) {
        _scope = key;
        _extra = key;
      } else {
        _scope = null;
      }
    }
    FunnelClient.instance.track(
      'blast_composed',
      buildId: widget.svc.buildId,
      props: {'suggested': widget.suggested, 'door': widget.door, 'audience': _scope ?? ''},
    );
    _loadReach();
  }

  /// WHO IT REACHES, read for the audience picked (EmailConsent, owner Sep 29
  /// 2026): the host sees before sending who gets it in Mimi, who by email,
  /// and who nothing reaches until text messages do.
  Future<void> _loadReach() async {
    final scope = _scope;
    if (scope == null) return;
    final r = await widget.svc.blastReach(_audience);
    if (!mounted || scope != _scope) return;
    setState(() => _reach = r);
  }

  int _reachOf(String k) {
    final v = _reach?[k];
    return v is int ? v : int.tryParse('${v ?? ''}') ?? 0;
  }

  /// Email goes to somebody in this audience – so a subject line means something.
  bool get _emails => _reachOf('email') > 0;

  @override
  void dispose() {
    _messageCtrl.dispose();
    _subjectCtrl.dispose();
    super.dispose();
  }

  List<String> get _channels => [
        if (_email) 'email',
        if (_push) 'push',
      ];

  bool get _canSend {
    if (_sending || _scope == null) return false;
    if (_messageCtrl.text.trim().isEmpty) return false;
    // Nobody in it: nothing to send to. (Everyone is never refused on a
    // count – the counts can lag the list, and the server knows who it is.)
    if (_scope == 'all') return true;
    final n = _count(_scope!);
    return n == null || n > 0;
  }

  String get _audience => _scope == 'all' ? 'everyone' : _scope!;

  /// Whose words these are: Mimi's while they are still the words she
  /// brought, else the host's (untagged).
  String? get _writtenBy {
    if (widget.writtenBy == null) return null;
    return _messageCtrl.text.trim() == _seed ? widget.writtenBy : null;
  }

  Future<void> _send() async {
    if (!_canSend) return;
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = EventPanel.popper(context);
    final message = _messageCtrl.text.trim();
    final subject = _subjectCtrl.text.trim();

    // Only send a subject when email is actually going out — otherwise it's a
    // field nobody saw filled in for a delivery that can't use it.
    final emailSubject = (_email || _emails) && subject.isNotEmpty ? subject : null;

    final ok = await widget.svc.broadcastAlert(
      message,
      channels: _channels,
      subject: emailSubject,
      audience: _audience,
      suggested: widget.suggested,
      writtenBy: _writtenBy,
    );

    if (!mounted) return;
    setState(() => _sending = false);
    if (ok) {
      navigator();
      messenger.showSnackBarCapped(
        const SnackBar(content: Text("Sent – it's on your desk under Done.")),
      );
    } else {
      messenger.showSnackBarCapped(
        const SnackBar(content: Text("Couldn't send that. Please try again.")),
      );
    }
  }

  // UX-AUDIT-3 M9 — SEND LATER. Written now, sent at a moment tied to the
  // event, so it follows the event if the date moves. The picks the audit
  // asked for, plus a time of the host's own. It shows on the desk under
  // Coming up until it goes.
  Future<void> _sendLater() async {
    if (!_canSend) return;
    final t = _t;
    final pick = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: eventPanelGround(t, house: context.house),
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (key, label) in const [
              ('morning_of', 'The morning of'),
              ('hour_before', 'An hour before it starts'),
              ('day_after', 'The day after'),
              ('at', 'Pick a time…'),
            ])
              ListTile(
                title: Text(label, style: TextStyle(color: t.text)),
                onTap: () => Navigator.of(c).pop(key),
              ),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;

    DateTime? at;
    if (pick == 'at') {
      final now = DateTime.now();
      final day = await showDatePicker(
        context: context,
        initialDate: now,
        firstDate: now,
        lastDate: now.add(const Duration(days: 365)),
      );
      if (day == null || !mounted) return;
      final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))));
      if (time == null || !mounted) return;
      at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    }

    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = EventPanel.popper(context);
    final (whenLabel, err) = await widget.svc.scheduleMessage(
      _messageCtrl.text.trim(),
      anchor: pick,
      at: at,
      audience: _audience,
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }
    navigator();
    messenger.showSnackBarCapped(
      SnackBar(content: Text("Scheduled for $whenLabel – it's on your desk under Coming up if you change your mind.")),
    );
  }

  // The event's palette — this page only ever opens in the event panel.
  DesignTokens get _t =>
      EventPanelScope.maybeOf(context)?.tokens ??
      DesignTokens.fallback(Theme.of(context).brightness);

  int _rsvpCount(String key) {
    final counts = widget.svc.rsvp?['counts'];
    if (counts is! Map) return 0;
    final v = counts[key];
    return v is int ? v : int.tryParse('$v') ?? 0;
  }

  /// Is a vote the platform runs open right now? (`not_voted` is null while
  /// nothing is being voted on.)
  bool get _voteOpen {
    final counts = widget.svc.rsvp?['counts'];
    return counts is Map && counts['not_voted'] != null;
  }

  /// How many an audience reaches, or null when that is not the host's to
  /// know (who has paid) or cannot be said.
  int? _count(String key) {
    if (key == widget.initialAudience && widget.reach != null) return widget.reach;
    // Everyone is everyone the send reaches – the co-hosts and the guests who
    // signed in as well as the guest list – so it is the server's count once
    // it has said (`blast_reach`'s `people`). The guest list alone said
    // "4 people" for a Blast that went to six (walk, Journey 33).
    final people = _reach?['people'];
    if (key == 'all' && _scope == 'all' && people is int) return people;
    return switch (key) {
      'all' => _rsvpCount('responded') + _rsvpCount('not_responded'),
      'going' || 'maybe' || 'not_responded' || 'no' || 'came' || 'not_voted' => _rsvpCount(key),
      'waitlist' => _rsvpCount('waiting'),
      'coming' => _rsvpCount('going') + _rsvpCount('maybe'),
      'unconfirmed' => widget.svc.unconfirmedCount,
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    final n = _scope == null ? null : _count(_scope!);

    final chips = <String>[
      'all',
      'going',
      'maybe',
      'not_responded',
      if (_rsvpCount('waiting') > 0) 'waitlist',
      if (_voteOpen) 'not_voted',
      if (_extra != null && !_hostAudiences.contains(_extra)) _extra!,
    ];

    return EventPanelPage(
      // "Blast", the host's word (owner, Sep 29 2026) – and short enough to
      // stand beside Later and Send on a device, where "Message people" was
      // cut to "Messag…" (walk, Journey 14).
      title: (widget.title ?? '').trim().isNotEmpty ? widget.title!.trim() : 'Blast',
      scroll: false,
      actions: [
        // UX-AUDIT-3 M9: the quieter second door – the same message, later.
        // An icon, so the title keeps its row (the toolbar rule: drop the
        // words, keep the icons – walk, Journey 14).
        IconButton(
          key: const ValueKey('compose-later'),
          tooltip: 'Send later',
          onPressed: _canSend ? _sendLater : null,
          icon: Icon(Icons.schedule_send_outlined, color: _canSend ? t.accent : t.textFaint),
        ),
        // THE ONE MAIN ACTION: the house primary in the event's colours — an
        // accent-filled stadium, falling back to the quiet ground while it
        // cannot send yet.
        FilledButton.icon(
          key: const ValueKey('compose-send'),
          onPressed: _canSend ? _send : null,
          style: FilledButton.styleFrom(
            backgroundColor: t.accent,
            foregroundColor: t.onAccent,
            disabledBackgroundColor: eventPanelGround(t, house: context.house),
            disabledForegroundColor: t.textFaint,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            minimumSize: const Size(0, 38),
            shape: const StadiumBorder(),
          ),
          icon: _sending
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: t.textFaint),
                )
              : const Icon(Icons.send_outlined, size: 18),
          // The top row stays one line: at large text the count leaves the
          // button (it is in the line under the chips too).
          label: Text(
            _sending
                ? 'Sending…'
                : (n != null && n > 0 && MediaQuery.textScalerOf(context).scale(1) <= 1.3 ? 'Send to $n' : 'Send'),
            style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800),
          ),
        ),
      ],
      child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
          children: [
            // Who a row is about, when it knows ("Priya, Jon, Ama").
            if (widget.items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  widget.items.take(4).join(', ') + (widget.items.length > 4 ? ' and ${widget.items.length - 4} more' : ''),
                  style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                ),
              ),
            const EventPanelSection('Who should get this?'),
            // ONE question, one either/or – and each answer carries its count,
            // so "Everyone" stops being an abstraction. Going, Maybe and
            // Haven't answered are always there, at zero too, and one with
            // nobody in it cannot be picked (nobody sends to nobody). Four
            // answers or more, so a value row that opens the list (pattern 3,
            // UX-AUDIT-13 X2) – it was a chip each.
            EventPanelChoice<String>(
              rowKey: const ValueKey('compose-audience'),
              question: 'Who should get this?',
              value: _scope,
              clearLabel: 'Pick who this goes to',
              tokens: t,
              options: [
                for (final key in chips)
                  PanelOption(
                    key,
                    _count(key) == null || key == 'all' ? (_audienceLabels[key] ?? key) : '${_audienceLabels[key] ?? key} · ${_count(key)}',
                    enabled: !(_count(key) == 0 && key != 'all'),
                    key: ValueKey('compose-audience:$key'),
                    icon: _audienceIcons[key] ?? Icons.group_outlined,
                  ),
              ],
              onChanged: (v) {
                setState(() {
                  _scope = v;
                  _reach = null;
                });
                _loadReach();
              },
            ),
            const SizedBox(height: 6),
            Text(
              _audienceHint(),
              style: TextStyle(fontSize: MimiType.caption, color: t.textMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('compose-message'),
              controller: _messageCtrl,
              minLines: 3,
              maxLines: 8,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Message',
                hintText: 'What do you want to tell them?',
                border: OutlineInputBorder(),
              ),
            ),
            // ONE DELIVERY RULE (owner, Sep 19 2026): every notification
            // reaches people the way a reminder does – push with the app,
            // email without, in-app always – and the PLATFORM picks, because a
            // host cannot know who has the app. Hidden, not deleted: the
            // plumbing (`channels`) is intact.
            if (_kHostPicksChannels) const SizedBox(height: 16),
            // Same one-row control as every other delivery choice in the app.
            if (_kHostPicksChannels) DeliveryChannels(
              label: 'Also send by',
              value: {if (_email) 'email', if (_push) 'push'},
              onChanged: _sending
                  ? null
                  : (next) => setState(() {
                      _email = next.contains('email');
                      _push = next.contains('push');
                    }),
            ),
            // HOW IT REACHES THEM (owner, Sep 29 2026): in Mimi always; by email
            // only where Mimi may email; by text message – coming soon, shown
            // so the host knows the channel for everyone else is on its way.
            if (_scope != null) ...[
              const SizedBox(height: 18),
              const EventPanelSection('How it reaches them'),
              EventPanelCard(
                children: [
                  EventPanelRow(
                    key: const ValueKey('compose-reach-app'),
                    icon: Icons.notifications_none,
                    title: 'In Mimi',
                    subtitle: _reach == null
                        ? 'In their alerts, and a push where they have the app'
                        : '${_reachOf('app')} · in their alerts, and a push where they have the app',
                  ),
                  EventPanelRow(
                    key: const ValueKey('compose-reach-email'),
                    icon: Icons.mail_outline,
                    title: 'By email',
                    subtitle: _emailLine(),
                  ),
                  EventPanelRow(
                    key: const ValueKey('compose-reach-text'),
                    icon: Icons.sms_outlined,
                    title: 'By text message',
                    titleColor: t.textFaint,
                    iconColor: t.textFaint,
                    subtitle: _reachOf('none') > 0
                        ? "For the ${_reachOf('none')} Mimi can't email – on its way"
                        : 'On its way',
                    trailing: _comingSoon(t),
                  ),
                ],
              ),
            ],
            // A subject line is an EMAIL thing, so it appears when email does.
            AnimatedSize(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: _email || _emails
                  ? Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: TextField(
                        controller: _subjectCtrl,
                        enabled: !_sending,
                        decoration: const InputDecoration(
                          labelText: 'Email subject (optional)',
                          hintText: 'Defaults to the message itself',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
    );
  }

  /// Who email reaches, in plain words: Mimi emails an address the person
  /// gave themselves, or one at a host's school or workplace (EmailConsent).
  String _emailLine() {
    if (_reach == null) return 'Anyone who gave Mimi their own address';
    final n = _reachOf('email');
    final domains = (_reach?['domains'] is List ? (_reach!['domains'] as List) : const []).map((d) => '$d').toList();
    final who = domains.isEmpty
        ? 'people who gave Mimi their own address'
        // Says WHY that domain (walk, Journey 35: "or are at walk-bell.test"
        // puzzled the host whose co-host's workplace it was).
        : 'people who gave their own address, or are at ${domains.join(' or ')} – ${domains.length == 1 ? 'a host\'s school or workplace' : 'hosts\' schools or workplaces'}';
    if (n == 0) return 'Nobody here – Mimi only emails $who';
    return '$n · $who';
  }

  Widget _comingSoon(DesignTokens t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: eventPanelGround(t, house: context.house),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text('Coming soon', style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: t.textMuted)),
      );

  String _audienceHint() {
    final scope = _scope;
    if (scope == null) return 'Pick who this goes to.';
    final n = _count(scope);
    // Where it lands, said once: not in the chat. How it reaches each person
    // is the section below.
    const lands = 'Not in the chat.';
    return switch (scope) {
      'all' => '${n ?? 0} people · $lands',
      'going' => '$n going · the people who said yes',
      'maybe' => '$n on the fence',
      'not_responded' => "$n haven't answered yet – a nudge, not a blast",
      'waitlist' => '$n waiting for a spot',
      'not_voted' => "$n haven't voted yet",
      'not_voted_place' => n == null ? "The people who haven't voted on the place" : "$n haven't voted on the place yet",
      'coming' => "$n coming – going and maybe",
      'unpaid' => "The people you haven't ticked as paid",
      'unconfirmed' => "$n said yes or maybe before the day moved, and not since",
      'no' => "$n said they can't make it",
      'came' => '$n came – including anyone checked in at the door',
      'members' => 'People with a Mimi account',
      'guests' => 'People who came by the link · each gets an email with their way back in',
      _ => lands,
    };
  }
}
