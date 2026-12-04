// lib/ui/notification_prefs_sheet.dart
//
// Notification settings — which categories show in the Timeline feed. Extracted
// from timeline_screen.dart so it can be opened from Manage alerts too (the
// Alerts tab no longer carries its own settings entry point).

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../services/user_channel_service.dart';
import '../widgets/mimi_loading.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/house_palette.dart';

/// Opens the notification-settings sheet. Adaptive per platform: a bottom sheet
/// on narrow/native, a centered dialog on wide/web.
Future<void> showNotificationPrefs(BuildContext context, UserChannelService svc) {
  return showAdaptiveSheet<void>(
    context: context,
    showDragHandle: true,
    backgroundColor: context.house.ground,
    maxWidth: 460,
    builder: (_) => MimiPanelTheme(
      child: NotificationPrefsSheet(svc: svc),
    ),
  );
}

class NotificationPrefsSheet extends StatefulWidget {
  const NotificationPrefsSheet({super.key, required this.svc});

  final UserChannelService svc;

  @override
  State<NotificationPrefsSheet> createState() => _NotificationPrefsSheetState();
}

class _NotificationPrefsSheetState extends State<NotificationPrefsSheet> {
  late Map<String, dynamic> _prefs;
  bool _saving = false;

  static const _channelLabels = <String, String>{
    'in_app': 'In-app',
    'email': 'Email',
    'push': 'Push',
  };

  // Quiet hours (push do-not-disturb). Saved through a DEDICATED channel
  // event (setQuietHours) rather than the wholesale prefs write below, so a
  // stale category map here can never clobber it — and vice versa.
  bool _qhEnabled = false;
  TimeOfDay _qhStart = const TimeOfDay(hour: 22, minute: 0);
  TimeOfDay _qhEnd = const TimeOfDay(hour: 7, minute: 0);

  @override
  void initState() {
    super.initState();
    _prefs = Map<String, dynamic>.from(
        widget.svc.myProfile?.notificationPrefs ?? const {});
    final qh = _prefs['quiet_hours'];
    if (qh is Map) {
      _qhEnabled = qh['enabled'] == true;
      _qhStart = _parseHhmm(qh['start']?.toString()) ?? _qhStart;
      _qhEnd = _parseHhmm(qh['end']?.toString()) ?? _qhEnd;
    }
  }

  static TimeOfDay? _parseHhmm(String? s) {
    if (s == null) return null;
    final parts = s.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h > 23 || m > 59) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  static String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _saveQuietHours() async {
    setState(() => _saving = true);
    final ok = await widget.svc.setQuietHours(
      enabled: _qhEnabled,
      start: _hhmm(_qhStart),
      end: _hhmm(_qhEnd),
    );
    if (ok) {
      // Keep the local wholesale-prefs snapshot in step: a category toggle
      // below writes _prefs verbatim, and a stale quiet_hours in it would
      // silently revert what we just saved.
      _prefs['quiet_hours'] = {
        'enabled': _qhEnabled,
        'start': _hhmm(_qhStart),
        'end': _hhmm(_qhEnd),
        'utc_offset_minutes': DateTime.now().timeZoneOffset.inMinutes,
      };
    }
    if (mounted) {
      setState(() => _saving = false);
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save quiet hours.')),
        );
      }
    }
  }

  Future<void> _pickQuietTime({required bool start}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start ? _qhStart : _qhEnd,
      helpText: start ? 'Quiet from' : 'Until',
    );
    if (picked == null) return;
    setState(() {
      if (start) {
        _qhStart = picked;
      } else {
        _qhEnd = picked;
      }
    });
    await _saveQuietHours();
  }

  // ── the card shell ────────────────────────────────────────────────────────
  //
  // ONE SHELL FOR EVERY CARD, so they cannot come apart. They had the same
  // values written twice and the two had already drifted by 6px of top
  // padding, which is the smaller half of why the sheet read as ragged.
  Widget _card({required Widget child, EdgeInsets? padding}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      // The matrix card lays out its own horizontal padding, because its rows
      // run edge to edge behind their dividers.
      padding: padding ?? const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: context.house.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.house.hairline),
      ),
      child: child,
    );
  }

  // A card's heading: the name, what it covers, and an optional control kept
  // on the FIRST LINE rather than floating beside a wrapped paragraph.
  Widget _cardHead(ThemeData theme, String title, String subtitle,
      {Widget? trailing}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.house.text,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  height: 1.35,
                  color: context.house.text.withValues(alpha: 0.62),
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 12), trailing],
      ],
    );
  }

  Widget _quietHoursCard(ThemeData theme) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // WAS A `SwitchListTile`, whose subtitle wraps to full width UNDER
          // the trailing switch — so a two-line subtitle ran beneath the
          // control and the card looked broken rather than dense. The switch
          // now sits beside the first line and the text keeps its own column.
          _cardHead(
            theme,
            'Quiet hours',
            // EN DASH. House style, and this string had the only em dash in
            // the sheet's shipping copy.
            'No push during this window – alerts still land in the feed',
            trailing: MimiToggle(
              value: _qhEnabled,
              onChanged: _saving
                  ? null
                  : (v) {
                      setState(() => _qhEnabled = v);
                      _saveQuietHours();
                    },
            ),
          ),
          if (_qhEnabled) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _timeButton(
                    theme,
                    Icons.bedtime_outlined,
                    'From',
                    _qhStart.format(context),
                    () => _pickQuietTime(start: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _timeButton(
                    theme,
                    Icons.wb_sunny_outlined,
                    'Until',
                    _qhEnd.format(context),
                    () => _pickQuietTime(start: false),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// A quiet-hours bound. The LABEL and the TIME are separate lines, so the
  /// time — the thing being set — is what the eye lands on. The old
  /// `OutlinedButton.icon` ran "From 10:00 PM" as one string at one weight.
  Widget _timeButton(ThemeData theme, IconData icon, String label, String time,
      VoidCallback onTap) {
    return Material(
      color: context.house.soft,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _saving ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 16, color: context.house.text.withValues(alpha: 0.7)),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: context.house.text.withValues(alpha: 0.6),
                      ),
                    ),
                    Text(
                      time,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: context.house.text,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Default: every channel on (mirrors Accounts.notification_channel_muted?).
  bool _chan(String cat, String ch) {
    final m = _prefs[cat];
    // REACH (Sep 2026): push used to default OFF everywhere but messages, and
    // the server honoured that, so almost nobody got a push for anything. A
    // message now reaches push like any other app's; only an explicit off
    // the person set stops it. Email is sent when there's no app installed.
    const def = true;
    if (m is Map && m[ch] != null) return m[ch] != false;
    return def;
  }

  Future<void> _setChan(String cat, String ch, bool val) async {
    final current = _prefs[cat];
    final m = current is Map
        ? Map<String, dynamic>.from(current)
        : <String, dynamic>{};
    m[ch] = val;
    setState(() {
      _prefs[cat] = m;
      _saving = true;
    });
    try {
      await widget.svc.updateProfile({'notification_prefs': _prefs});
    } catch (_) {
      if (mounted) {
        setState(() {
          m[ch] = !val;
          _prefs[cat] = m;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ── the matrix ────────────────────────────────────────────────────────────
  //
  // THIS IS A TABLE AND IT WANTED TO BE DRAWN AS ONE. Seven categories times
  // three channels is a matrix, and drawing it as seven cards of three pills
  // made 21 controls of equal weight with the channel names repeated seven
  // times over — so the most repeated element on the sheet was the least
  // varying information on it, and there was exactly one level of hierarchy
  // for three levels of meaning.
  //
  // The channel is named ONCE, as a column header, and the categories become
  // rows under it. Three things follow:
  //
  //   * the column scan works. "What pushes my device" is one look down one
  //     column, which is the question somebody opens this sheet holding.
  //   * the rows can be GROUPED, which is where the hierarchy comes from:
  //     header → group → row → cell, against a flat list of cards.
  //   * a channel a category never uses is drawn as an em dash rather than
  //     omitted. Three of these are in-app only, and the old layout said so
  //     by showing one lonely pill with no hint why the other two were
  //     missing — absence read as a rendering accident.
  //
  // Fixed-width cells (not Expanded) so the header labels sit exactly over
  // the cells they name at every width.
  //
  // 66 rather than 58 because the widest header ("IN-APP", uppercase with
  // letter-spacing) wrapped to two lines at the narrower value and dragged
  // the whole header row taller. The label column keeps the remainder, which
  // is ample at every width this sheet opens at.
  static const double _cellW = 66;

  Widget _channelHeader(ThemeData theme, List<String> channels) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: [
          const Spacer(),
          for (final ch in channels)
            SizedBox(
              width: _cellW,
              child: Text(
                (_channelLabels[ch] ?? ch).toUpperCase(),
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 9.5,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w700,
                  color: context.house.text.withValues(alpha: 0.45),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _groupLabel(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      // The house small-caps group label (DESIGN-SYSTEM.md rule 5).
      child: RoleLabel(text),
    );
  }

  /// One category, and its cell under each channel column.
  Widget _matrixRow(
    ThemeData theme,
    String cat,
    String title,
    String subtitle,
    List<String> channels,
    List<String> offered, {
    bool divider = true,
  }) {
    return Container(
      decoration: divider
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.house.hairline, width: 0.7),
              ),
            )
          : null,
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: context.house.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: MimiType.caption,
                    height: 1.3,
                    color: context.house.text.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
          for (final ch in channels)
            SizedBox(
              width: _cellW,
              child: Center(
                child: offered.contains(ch)
                    ? _cell(theme, cat, ch)
                    : Text(
                        '–',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: context.house.text.withValues(alpha: 0.22),
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  /// One intersection. A filled brand disc when on, a hollow ring when off —
  /// readable at a glance down a column, which a checkbox's tick is not.
  Widget _cell(ThemeData theme, String cat, String ch) {
    final on = _chan(cat, ch);
    return Semantics(
      checked: on,
      label: '${_channelLabels[ch] ?? ch} for $cat',
      child: InkResponse(
        radius: 22,
        onTap: _saving ? null : () => _setChan(cat, ch, !on),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on ? MimiLoading.brand : Colors.transparent,
            border: Border.all(
              color: on
                  ? MimiLoading.brand
                  : context.house.text.withValues(alpha: 0.22),
              width: 1.5,
            ),
          ),
          child: on
              ? const Icon(Icons.check, size: 15, color: Colors.white)
              : null,
        ),
      ),
    );
  }


  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const all = ['in_app', 'email', 'push'];
    const inAppOnly = ['in_app'];
    return SafeArea(
      child: SingleChildScrollView(
        // ONE GUTTER FOR THE WHOLE SHEET. The header sat at 20 and the cards
        // at 12, so nothing lined up with the title above it — and the cards
        // carried their own horizontal margins, which is why there were two
        // numbers to disagree in the first place.
        //
        // The top matches the sides rather than being its own number: the
        // title was sitting almost on the panel's edge, which reads as the
        // sheet having been cropped rather than laid out. Square on three
        // sides, with the last card's own 10 making up the bottom.
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          // THE RAGGED RIGHT EDGE, in one word. With `start`, every card sized
          // to its OWN text — so "Quiet hours" (the longest subtitle) was the
          // widest card, "Friend requests" the narrowest, and the sheet had no
          // right edge at all. `stretch` gives them the column's width and the
          // cards finally read as a list.
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const MimiPanelTitle(
              title: 'Notification settings',
              // Matches the gear that opens it, rather than the sliders icon
              // of the room this sheet used to live inside.
              icon: Icons.settings_outlined,
            ),
            const SizedBox(height: 4),
            Text(
              'Choose how each kind of notification reaches you.',
              style: theme.textTheme.bodySmall?.copyWith(
                height: 1.4,
                color: context.house.text.withValues(alpha: 0.62),
              ),
            ),
            const SizedBox(height: 16),
            _quietHoursCard(theme),
            const SizedBox(height: 4),
            // ONE CARD FOR THE WHOLE MATRIX. Quiet hours keeps its own above,
            // because it is a different object — a window of time, not a cell
            // in this table — and giving it the same frame as a row here would
            // say it belongs to the grid.
            _card(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _channelHeader(theme, all),

                  // YOUR EVENTS — the three that can reach a device, and the
                  // three somebody actually comes here to change.
                  _groupLabel(theme, 'Your events'),
                  // RUNNING-PLAN: Mimi's own manager is its own category. It
                  // used to land in "My alerts", so muting the alerts you set
                  // up silenced your event manager too, with no way to tell
                  // them apart.
                  // Group chat in events you're in: a push when you have the
                  // app. NEVER EMAIL (owner, Sep 29 2026) – the chat stays in
                  // the app, and what is new there rides the event's other
                  // emails (ChatDelivery) – so its email cell is a dash.
                  _matrixRow(theme, 'messages', 'Group chat',
                      "Chat in events you're in",
                      all, const ['in_app', 'push']),
                  // Its own switch: DMs rode "messages" and a host who
                  // silenced a busy group chat silenced their DMs with it.
                  _matrixRow(theme, 'direct_messages', 'Direct messages',
                      'When someone messages you',
                      all, all),
                  _matrixRow(theme, 'event', 'From Mimi',
                      'What your event manager notices and does for you',
                      all, all),
                  _matrixRow(theme, 'my_alerts', 'My alerts',
                      'Alerts, reminders and automations you set up',
                      all, all),
                  _matrixRow(theme, 'app_activity', 'Event activity',
                      'Notifications from events you\'re in, sent by others',
                      all, all,
                      divider: false),

                  // PEOPLE — in-app only, every one of them, which the em
                  // dashes in the other two columns now say out loud.
                  _groupLabel(theme, 'People'),
                  _matrixRow(theme, 'social', 'Visits & guestbook',
                      'When someone visits or signs one of your events',
                      all, inAppOnly),
                  // A request reaches a device and an inbox, so all three
                  // switches are real (it used to send under "social").
                  _matrixRow(theme, 'friend_requests', 'Friend requests',
                      'When someone adds you or says yes', all, all),
                  // PUBLIC-MEMORIES-PLAN: a friend's new memory, and a
                  // friend's photos in one – events you were not at.
                  _matrixRow(theme, 'friends_memories', "Friends' memories",
                      'When a friend shares a memory or photos from an event',
                      all, all),
                  _matrixRow(theme, 'community', 'Community activity',
                      'Updates from the community', all, inAppOnly,
                      divider: false),
                ],
              ),
            ),
            // PERSON-MUTE: the people whose notifications arrive silently,
            // and the way back. Muted from their profile card.
            ListenableBuilder(
              listenable: widget.svc,
              builder: (context, _) {
                final people = widget.svc.mutedPeople;
                if (people.isEmpty) return const SizedBox.shrink();
                return _card(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _groupLabel(theme, 'Muted people'),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Text(
                        'What they send still arrives – no push, no email, no badge. They are not told.',
                        style: theme.textTheme.bodySmall?.copyWith(color: context.house.muted),
                      ),
                    ),
                    for (final p in people)
                      ListTile(
                        dense: true,
                        title: Text('${p['name'] ?? 'Someone'}'),
                        subtitle: '${p['handle'] ?? ''}'.isEmpty ? null : Text('@${p['handle']}'),
                        trailing: TextButton(
                          onPressed: p['user_id'] is int
                              ? () => widget.svc.setPersonMuted(p['user_id'] as int, false)
                              : null,
                          child: const Text('Unmute'),
                        ),
                      ),
                  ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
