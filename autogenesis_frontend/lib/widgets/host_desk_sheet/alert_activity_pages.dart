part of '../host_desk_sheet.dart';

// The desk's per-alert page and the host activity page.
// Split out of host_desk_sheet.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in host_desk_sheet.dart.

// ── ONE ALERT (RUN-IT-PLAN §3) ──────────────────────────────────────────────
//
// What the old Alerts panel's row and its menu did for one of the host's own
// alerts, on the same user-channel calls: where it reaches them, pause,
// change it in words, send a test, delete. Opened from the host's own group
// under Coming up on the desk (AUTOMATIONS, Sep 25 2026 – it was "Your
// alerts", a link under the desk).
class _AlertPage extends StatefulWidget {
  const _AlertPage({
    required this.user,
    this.svc,
    required this.ruleId,
    required this.tokens,
    required this.rsvpActs,
    required this.onRsvpActs,
    required this.chips,
  });

  final UserChannelService user;
  final int ruleId;
  final DesignTokens? tokens;

  /// The event's channel, where an EVENT alert's change is previewed
  /// (EVENT-ALERTS-PLAN §3.4). Null keeps "Change it" on the old path.
  final BuildChannelService? svc;

  /// Whether alerts may close or reopen RSVPs — ONE setting for all of the
  /// host's alerts (the `alerts` act family), shown on the alert that has
  /// such an action. Null when the viewer is not the owner.
  final bool rsvpActs;
  final Future<void> Function(bool on)? onRsvpActs;

  /// The desk's compact channel chips, so the row that set this alert up and
  /// the page that changes it draw the same control.
  final Widget Function(Set<String> value, ValueChanged<Set<String>>? onChanged)
  chips;

  @override
  State<_AlertPage> createState() => _AlertPageState();
}

class _AlertPageState extends State<_AlertPage> {
  Map<String, dynamic>? _rule;
  bool _loading = true;
  bool _busy = false;
  late bool _rsvpActs = widget.rsvpActs;
  final _describe = TextEditingController();

  /// An event alert's change, read back before it is saved:
  /// `{token, sentence, detail}` from `preview_watch`.
  Map<String, dynamic>? _changePreview;

  /// Read the host's change as Mimi would make it; nothing is saved yet.
  Future<void> _previewChange(String text) async {
    final svc = widget.svc;
    if (svc == null) return;
    await _run(() async {
      final reply = await svc.previewWatch(text, ruleId: widget.ruleId);
      if (mounted) setState(() => _changePreview = reply);
    });
  }

  /// Save the change exactly as it was read: same alert, same history.
  Future<void> _saveChange() async {
    final svc = widget.svc;
    final token = _changePreview?['token'];
    if (svc == null || token == null) return;
    await _run(() async {
      try {
        await svc.commitWatch('$token');
      } on WatchPreviewExpired {
        final again = await svc.previewWatch(_describe.text.trim(), ruleId: widget.ruleId);
        if (mounted) setState(() => _changePreview = again);
        throw Exception('Review the updated preview and save again.');
      }
      _describe.clear();
      if (mounted) setState(() => _changePreview = null);
    }, done: 'Changed.');
  }

  DesignTokens? get _t =>
      widget.tokens ?? EventPanelScope.maybeOf(context)?.tokens;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _describe.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await widget.user.listNotificationRules();
    } catch (_) {}
    if (!mounted) return;
    final found = widget.user.notifications.where(
      (r) => r['id'] == widget.ruleId,
    );
    setState(() {
      _rule = found.isEmpty ? null : Map<String, dynamic>.from(found.first);
      _loading = false;
    });
  }

  Future<void> _run(Future<void> Function() op, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await op();
      if (done != null)
        messenger.showSnackBarCapped(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBarCapped(
        SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _load();
  }

  /// An example change that fits the alert in front of the host – a time
  /// alert was offered "Only once 25 are going" (WALK-LOG journey 4).
  String _changeHint(dynamic kind) => switch ('$kind') {
    'time' => 'Make it 3 hours before',
    'still' => 'Make it Thursday instead',
    'named' => 'When Ann answers instead',
    _ => 'Only once 25 are going',
  };

  Set<String> _optIns(dynamic list) => list is List
      ? list.map((e) => '$e').where((e) => e == 'push' || e == 'email').toSet()
      : <String>{};

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this alert?'),
        content: const Text(
          'Mimi stops watching for it. Anything it already told you stays in Activity.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            style: eventPanelDangerStyle(),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final close = EventPanel.popper(context);
    await _run(
      () => widget.user.deleteNotificationRule(widget.ruleId),
      done: 'Deleted – Mimi stopped watching for it.',
    );
    close();
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    final rule = _rule;
    final muted = t?.textMuted ?? context.house.muted;
    final body = t?.textStrong ?? context.house.text;

    Widget line(String text, {Color? color, double size = 13}) => Text(
      text,
      style: TextStyle(fontSize: size, height: 1.4, color: color ?? muted),
    );

    if (_loading) {
      return const EventPanelPage(
        title: 'Your alert',
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 40),
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }
    if (rule == null) {
      return EventPanelPage(
        title: 'Your alert',
        child: line('This alert is gone – it may have been deleted.'),
      );
    }

    final enabled = rule['enabled'] != false;
    final paused = rule['paused_reason']?.toString();
    final eventShape = rule['event_shape'] == true && widget.svc != null;
    final canDescribe =
        eventShape ||
        ((rule['editable'] is Map) &&
            (rule['editable'] as Map)['semantic'] == true);
    final hasEventAction =
        rule['on_fire_actions'] is List &&
        (rule['on_fire_actions'] as List).isNotEmpty;
    // This alert asks to close or reopen RSVPs, which only happens while the
    // event's switch below is on. Off is allowed – the host may want it off –
    // but the alert must not look like it will do what it won't.
    final asksRsvpAct =
        rule['on_fire_actions'] is List &&
        (rule['on_fire_actions'] as List).any(
          (a) => a is Map && a['type'] == 'event_action',
        );
    final last = relativeTimeLabel(rule['last_fired_at'], 'Last told you ');
    final fired = (rule['fire_count'] as num?)?.toInt() ?? 0;

    return EventPanelPage(
      title: 'Your alert',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${rule['display_text'] ?? 'Your alert'}',
            style: roleStyle(TextRole.section, tokens: t, color: body, house: context.house).copyWith(
              height: 1.3,
            ),
          ),
          if ('${rule['source_prompt'] ?? ''}'.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            line('You asked: "${rule['source_prompt']}"'),
          ],
          // AUTOMATIONS: what it does beyond telling you, in the words the
          // desk showed before it was set up.
          for (final a in (rule['on_fire_actions'] is List ? rule['on_fire_actions'] as List : const []))
            if (a is Map && a['type'] == 'page_edit') ...[
              const SizedBox(height: 4),
              line('${a['summary'] ?? ''}'.isEmpty ? 'Changes the page' : 'Changes the page: ${a['summary']}'),
            ] else if (a is Map && a['type'] == 'notify_all' && '${a['message'] ?? ''}'.isNotEmpty) ...[
              const SizedBox(height: 4),
              line('Everyone on the event gets: “${a['message']}”'),
            ],
          const SizedBox(height: 4),
          line(
            [
              last ?? 'Not triggered yet',
              if (fired > 1) '$fired times so far',
            ].join(' · '),
            size: 12.5,
          ),
          if (paused != null) ...[
            const SizedBox(height: 10),
            line('Mimi paused this: $paused', color: context.house.headsUp),
          ],
          // ONE SETTINGS CARD (UX-AUDIT-13 X2/X3): on/off as switches on their
          // rows in the event's colours – they were Material SwitchListTiles –
          // and "Email too" a switch rather than a toggle chip. In-app and the
          // device are always on, so they are the line, not a control.
          const EventPanelSection('This alert'),
          EventPanelCard(
            tokens: t,
            indent: 0,
            children: [
              EventPanelSwitchRow(
                key: const ValueKey('alert-on'),
                tokens: t,
                title: enabled && paused == null ? 'On' : 'Paused',
                subtitle: 'Paused alerts keep their history',
                value: enabled && paused == null,
                onChanged: _busy
                    ? null
                    : (v) => _run(
                        () => widget.user.setNotificationRuleEnabled(
                          widget.ruleId,
                          v,
                        ),
                      ),
              ),
              EventPanelSwitchRow(
                key: const ValueKey('alert-email'),
                tokens: t,
                title: 'Email me too',
                subtitle: 'It always reaches you in the event and on your device',
                value: _optIns(rule['channels']).contains('email'),
                onChanged: _busy
                    ? null
                    : (v) => _run(() async {
                        final next = {..._optIns(rule['channels'])};
                        v ? next.add('email') : next.remove('email');
                        await widget.user.updateNotificationRule(widget.ruleId, {
                          'channels': next.toList(),
                        });
                      }),
              ),
              if (hasEventAction && widget.onRsvpActs != null)
                EventPanelSwitchRow(
                  key: const ValueKey('alert-rsvp-acts'),
                  tokens: t,
                  title: 'Let it close or reopen RSVPs',
                  subtitle: asksRsvpAct && !_rsvpActs
                      ? "Off, so this alert tells you and leaves RSVPs alone. Applies to all your alerts"
                      : 'Applies to all your alerts',
                  subtitleColor: asksRsvpAct && !_rsvpActs ? context.house.headsUp : null,
                  value: _rsvpActs,
                  onChanged: _busy
                      ? null
                      : (v) async {
                          setState(() => _rsvpActs = v);
                          await widget.onRsvpActs!(v);
                        },
                ),
              EventPanelRow(
                tokens: t,
                title: 'Send me a test',
                subtitle: 'Runs it now with live numbers',
                trailing: FilledButton(
                  style: eventPanelPillStyle(t, compact: true, house: context.house),
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          final err = await widget.user.runRuleNow(
                            widget.ruleId,
                          );
                          if (err != null) throw Exception(err);
                        }, done: 'Sent – it is in Activity.'),
                  child: const Text('Test'),
                ),
              ),
            ],
          ),
          if (canDescribe) ...[
            const EventPanelSection('Change it'),
            TextField(
              controller: _describe,
              minLines: 1,
              maxLines: 3,
              // A new request makes the reading below out of date.
              onChanged: (_) {
                if (_changePreview != null) setState(() => _changePreview = null);
              },
              decoration: InputDecoration(
                hintText: _changeHint(rule['shape_kind']),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            // EVENT-ALERTS-PLAN §3.4: an event alert shows the new sentence
            // first, and Save keeps the same alert with the new line.
            if (_changePreview != null) ...[
              EventPanelCard(
                tokens: t,
                indent: 0,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_changePreview!['sentence'] ?? ''}',
                          style: TextStyle(
                            fontSize: MimiType.rowTitle,
                            fontWeight: FontWeight.w700,
                            color: body,
                          ),
                        ),
                        if ('${_changePreview!['detail'] ?? ''}'.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          line('${_changePreview!['detail']}', size: 12.5),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
                onPressed: _busy
                    ? null
                    : () {
                        final text = _describe.text.trim();
                        if (text.isEmpty) return;
                        if (eventShape) {
                          _changePreview == null ? _previewChange(text) : _saveChange();
                          return;
                        }
                        _run(() async {
                          await widget.user.editNotificationRulePrompt(
                            widget.ruleId,
                            text,
                          );
                          _describe.clear();
                        }, done: 'Changed.');
                      },
                child: Text(eventShape && _changePreview != null ? 'Save' : 'Change it'),
              ),
            ),
          ],
          if (eventShape)
            TextButton.icon(
              icon: const Icon(Icons.tune),
              label: const Text('Replace condition and action'),
              onPressed: _busy ? null : () async {
                final saved = await pushEventPanelPage<bool>(
                  context, (_) => EventAlertForm(svc: widget.svc!, ruleId: widget.ruleId, email: _optIns(rule['channels']).contains('email')),
                );
                if (saved == true && mounted) await _load();
              },
            ),
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(foregroundColor: context.house.danger),
              onPressed: _busy ? null : _delete,
              child: const Text('Delete this alert'),
            ),
          ),
        ],
      ),
    );
  }
}


// ── ONE AUTOMATION (AUTOMATIONS, owner Sep 25 2026) ─────────────────────────
//
// One of the host's own "when…, do…" or "every…" automations that lives in
// the page (a schedule, a trigger, a one-off) rather than in their alerts.
// The same page an alert gets, in the same order: what it does and what they
// asked, On/Paused, Send me a test, when it runs (the one edit that is a
// number, not a sentence – the old schedule sheet's controls), change it in
// words (read back before it is saved, and the new one replaces this), and
// delete. Opened from the host's group under Coming up.
class _AutomationPage extends StatefulWidget {
  const _AutomationPage({
    required this.user,
    required this.svc,
    required this.rowId,
    required this.tokens,
    this.title,
  });

  final UserChannelService user;
  final BuildChannelService svc;

  /// The Running row id: `auto:<kind>:<id>`.
  final String rowId;
  final DesignTokens? tokens;

  /// The row's own title, shown while the page loads its entry.
  final String? title;

  @override
  State<_AutomationPage> createState() => _AutomationPageState();
}

class _AutomationPageState extends State<_AutomationPage> {
  Map<String, dynamic>? _entry;
  bool _loading = true;
  bool _busy = false;
  final _describe = TextEditingController();
  Map<String, dynamic>? _changePreview;

  static const Map<int, String> _cadenceOptions = {
    60: 'every hour',
    360: 'every 6 hours',
    720: 'every 12 hours',
    1440: 'every day',
    4320: 'every 3 days',
    10080: 'every week',
  };

  static const Map<int, String> _leadOptions = {
    60: '1 hour before',
    360: '6 hours before',
    1440: '1 day before',
    4320: '3 days before',
    10080: '1 week before',
  };

  List<String> get _parts => widget.rowId.split(':');
  String get _kind => _parts.length > 1 ? _parts[1] : '';
  String get _id => _parts.length > 2 ? _parts.sublist(2).join(':') : '';

  DesignTokens? get _t => widget.tokens ?? EventPanelScope.maybeOf(context)?.tokens;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _describe.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    Map<String, dynamic>? found;
    try {
      final all = await widget.user.listAutomations(widget.svc.buildId);
      final list = all[switch (_kind) {
        'reminder' => 'reminders',
        'condition' => 'conditions',
        'once' => 'once',
        _ => 'scheduled',
      }];
      if (list is List) {
        for (final e in list) {
          if (e is Map && '${e['id']}' == _id) found = Map<String, dynamic>.from(e);
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _entry = found;
      _loading = false;
    });
  }

  Future<void> _run(Future<void> Function() op, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await op();
      if (done != null) messenger.showSnackBarCapped(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBarCapped(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _load();
  }

  int _minutes(dynamic v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('$v') ?? 0);

  /// When it runs, in the list's own words.
  String? _when(Map<String, dynamic> e) => switch (_kind) {
        'scheduled' => e['cadence_label']?.toString(),
        'reminder' => e['lead_label']?.toString(),
        'condition' => e['condition_label'] == null ? null : 'When ${e['condition_label']}',
        'once' => e['fires_label']?.toString(),
        _ => null,
      };

  /// Read the new words as Mimi would set them up; nothing is saved yet.
  Future<void> _previewChange(String text) async {
    await _run(() async {
      final reply = await widget.svc.previewWatch(text, replaces: widget.rowId);
      if (mounted) setState(() => _changePreview = reply);
    });
  }

  /// Save the new one exactly as it was read; it replaces this one.
  Future<void> _saveChange() async {
    final token = _changePreview?['token'];
    if (token == null) return;
    final close = EventPanel.popper(context);
    var saved = false;
    await _run(() async {
      try {
        await widget.svc.commitWatch('$token');
      } on WatchPreviewExpired {
        final again = await widget.svc.previewWatch(_describe.text.trim(), replaces: widget.rowId);
        if (mounted) setState(() => _changePreview = again);
        throw Exception('Review the updated preview and save again.');
      }
      saved = true;
    }, done: 'Changed.');
    // This one is gone now; the new one is in the list.
    if (saved) close();
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this automation?'),
        content: const Text('It stops running. Anything it already did stays in Activity.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep it')),
          FilledButton(style: eventPanelDangerStyle(), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final close = EventPanel.popper(context);
    await _run(() => widget.user.deleteAutomation(widget.svc.buildId, _kind, _id), done: 'Deleted – it stopped running.');
    close();
  }

  Future<void> _pickTime(Map<String, dynamic> e) async {
    final at = e['at_minute'] is int ? e['at_minute'] as int : null;
    final picked = await showTimePicker(
      context: context,
      initialTime: at != null ? TimeOfDay(hour: at ~/ 60, minute: at % 60) : TimeOfDay.now(),
    );
    if (picked == null) return;
    await _run(
      () => widget.user.setAutomationTime(widget.svc.buildId, _id, picked.hour * 60 + picked.minute, DateTime.now().timeZoneOffset.inMinutes),
      done: 'Changed.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    final e = _entry;
    final muted = t?.textMuted ?? context.house.muted;
    final body = t?.textStrong ?? context.house.text;

    Widget line(String text, {Color? color, double size = 13}) =>
        Text(text, style: TextStyle(fontSize: size, height: 1.4, color: color ?? muted));

    if (_loading) {
      return const EventPanelPage(
        title: 'Your automation',
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 40),
          child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      );
    }
    if (e == null) {
      return EventPanelPage(title: 'Your automation', child: line('This automation is gone – it may have been deleted.'));
    }

    final enabled = e['enabled'] != false;
    final pausable = _kind != 'once';
    final when = _when(e);
    final effects = e['effects'] is List ? (e['effects'] as List).map((x) => '$x').where((x) => x.isNotEmpty).toList() : const <String>[];
    final asked = '${e['asked'] ?? ''}'.trim();

    return EventPanelPage(
      title: 'Your automation',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${e['summary'] ?? widget.title ?? 'Your automation'}',
            style: roleStyle(TextRole.section, tokens: t, color: body, house: context.house).copyWith(height: 1.3),
          ),
          if (asked.isNotEmpty) ...[
            const SizedBox(height: 4),
            line('You asked: "$asked"'),
          ],
          if (when != null && when.isNotEmpty) ...[
            const SizedBox(height: 4),
            line(when, size: 12.5),
          ],
          if (effects.length > 1) ...[
            const EventPanelSection('What it does'),
            for (final x in effects) line('• $x'),
          ],
          const EventPanelSection('This automation'),
          EventPanelCard(
            tokens: t,
            indent: 0,
            children: [
              if (pausable)
                EventPanelSwitchRow(
                  key: const ValueKey('automation-on'),
                  tokens: t,
                  title: enabled ? 'On' : 'Paused',
                  subtitle: 'Paused automations keep their history',
                  value: enabled,
                  onChanged: _busy ? null : (v) => _run(() => widget.user.setAutomationEnabled(widget.svc.buildId, _kind, _id, v)),
                ),
              EventPanelRow(
                tokens: t,
                title: 'Send me a test',
                subtitle: 'Sends you what it would say – it changes nothing',
                trailing: FilledButton(
                  style: eventPanelPillStyle(t, compact: true, house: context.house),
                  onPressed: _busy ? null : () => _run(() => widget.user.testAutomation(widget.svc.buildId, _kind, _id), done: 'Sent – it is in Activity.'),
                  child: const Text('Test'),
                ),
              ),
            ],
          ),
          // THE ONE EDIT THAT IS A NUMBER: how often, or how far ahead.
          if (_kind == 'scheduled' || _kind == 'reminder') ...[
            EventPanelSection(_kind == 'reminder' ? 'How far ahead' : 'When it runs'),
            if (_kind == 'scheduled' && e['mode'] == 'time')
              line('${e['cadence_label'] ?? 'At a set time'}', color: body, size: 14)
            else
              // HOW OFTEN / HOW FAR AHEAD: a value row that opens the list
              // (pattern 3, UX-AUDIT-13 X2) – it was a dropdown.
              Builder(builder: (context) {
                final options = _kind == 'reminder' ? _leadOptions : _cadenceOptions;
                final current = _minutes(_kind == 'reminder' ? e['within_minutes'] : e['every_minutes']);
                return EventPanelChoice<int>(
                  // Keyed on the stored value, so a reload after a change draws
                  // what the server now holds.
                  key: ValueKey('cadence:$current'),
                  rowKey: const ValueKey('automation-cadence'),
                  question: _kind == 'reminder' ? 'How far ahead' : 'How often',
                  value: options.containsKey(current) ? current : null,
                  clearLabel: '${(_kind == 'reminder' ? e['lead_label'] : e['cadence_label']) ?? 'Custom'}',
                  tokens: t,
                  options: [for (final o in options.entries) PanelOption(o.key, o.value)],
                  onChanged: _busy ? null : (v) => _run(() => widget.user.setAutomationCadence(widget.svc.buildId, _kind, _id, v), done: 'Changed.'),
                );
              }),
            if (_kind == 'scheduled') ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                // The other way to say when: a link under the answer.
                child: TextButton.icon(
                  style: eventPanelLinkStyle(t, house: context.house),
                  onPressed: _busy ? null : () => _pickTime(e),
                  icon: const Icon(Icons.schedule, size: 17),
                  label: Text(e['mode'] == 'time' ? 'Run at a different time' : 'Run at a set time instead'),
                ),
              ),
            ],
          ],
          const EventPanelSection('Change it'),
          TextField(
            controller: _describe,
            minLines: 1,
            maxLines: 3,
            onChanged: (_) {
              if (_changePreview != null) setState(() => _changePreview = null);
            },
            decoration: const InputDecoration(hintText: 'Say what it should do instead', border: OutlineInputBorder(), isDense: true),
          ),
          const SizedBox(height: 8),
          if (_changePreview != null) ...[
            EventPanelCard(
              tokens: t,
              indent: 0,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${_changePreview!['sentence'] ?? ''}', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: body)),
                      for (final k in ['detail', 'edit', 'warning'])
                        if ('${_changePreview![k] ?? ''}'.isNotEmpty) ...[const SizedBox(height: 2), line('${_changePreview![k]}', size: 12.5)],
                      if ('${_changePreview!['words'] ?? ''}'.isNotEmpty) ...[const SizedBox(height: 6), line('“${_changePreview!['words']}”', color: body)],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
              onPressed: _busy
                  ? null
                  : () {
                      final text = _describe.text.trim();
                      if (text.isEmpty) return;
                      _changePreview == null ? _previewChange(text) : _saveChange();
                    },
              child: Text(_changePreview != null ? 'Save' : 'Change it'),
            ),
          ),
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(foregroundColor: context.house.danger),
              onPressed: _busy ? null : _delete,
              child: const Text('Delete this automation'),
            ),
          ),
        ],
      ),
    );
  }
}

// ── ACTIVITY (RUN-IT-PLAN part 2, §B) ───────────────────────────────────────
//
// A host's one history of their event: what is coming, then everything that
// happened, once each — the desk's log plus only the pushes the log does not
// already say (`Autogenesis.Activity`). It replaced the host's "Just you" in
// Messages, which listed most of the same things a second time. Opening it
// reads this event's notifications, on the server.
//
// Pops with a Running row id when the host taps an entry that belongs to a
// job or an alert, so the desk can open it.
class _ActivityPage extends StatefulWidget {
  const _ActivityPage({
    required this.svc,
    required this.userSvc,
    required this.tokens,
    required this.owner,
    required this.onUndo,
  });

  final BuildChannelService svc;
  final UserChannelService? userSvc;
  final DesignTokens? tokens;
  final bool owner;
  final Future<void> Function(Map<String, dynamic> undo) onUndo;

  @override
  State<_ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<_ActivityPage> {
  List<Map<String, dynamic>>? _entries;
  List<Map<String, dynamic>> _coming = const [];

  DesignTokens? get _t => widget.tokens ?? EventPanelScope.maybeOf(context)?.tokens;

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.userSvc?.markBuildRead(widget.svc.buildId);
    });
  }

  List<Map<String, dynamic>> _maps(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];

  Future<void> _load() async {
    final reply = await widget.svc.hostActivity();
    if (!mounted) return;
    setState(() {
      _entries = _maps(reply['entries']);
      _coming = _maps((reply['coming'] is Map) ? (reply['coming'] as Map)['rows'] : null);
    });
  }

  String _day(DateTime at) {
    final now = DateTime.now();
    final d = DateTime(at.year, at.month, at.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(d).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    if (diff < 7) return days[at.weekday - 1];
    return '${days[at.weekday - 1]} ${at.day} ${months[at.month - 1]}';
  }

  String _clock(DateTime at) {
    final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
    final m = at.minute.toString().padLeft(2, '0');
    return '$h:$m ${at.hour >= 12 ? 'PM' : 'AM'}';
  }

  (IconData, String) _who(String? who) => switch (who) {
        'you' => (Icons.person_outline, 'You'),
        'guests' => (Icons.people_outline, 'Guests'),
        'alert' => (Icons.notifications_active_outlined, 'Your alert'),
        _ => (Icons.auto_awesome, 'Mimi'),
      };

  @override
  Widget build(BuildContext context) {
    final t = _t;
    final entries = _entries;
    final body = t?.textStrong ?? context.house.text;
    final muted = t?.textMuted ?? context.house.muted;
    final faint = t?.textFaint ?? context.house.faint;

    if (entries == null) {
      return const EventPanelPage(
        title: 'Activity',
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 40),
          child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      );
    }

    // By day, newest first — the server already sorted them.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final e in entries) {
      final at = DateTime.tryParse('${e['at']}')?.toLocal();
      groups.putIfAbsent(at == null ? 'Earlier' : _day(at), () => []).add(e);
    }

    Widget entry(Map<String, dynamic> e) {
      final (icon, who) = _who(e['who']?.toString());
      final at = DateTime.tryParse('${e['at']}')?.toLocal();
      final unread = e['unread'] == true;
      final row = e['row']?.toString();
      final undo = e['undo'];
      return InkWell(
        onTap: row == null || row.isEmpty ? null : () => Navigator.of(context).pop(row),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Mimi's own lines wear her face; the others say who by icon.
              if (who == 'Mimi') const MimiStar(size: 32) else eventPanelIconDot(t, icon, size: 32, house: context.house),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${e['text'] ?? ''}',
                      style: TextStyle(
                        fontSize: MimiType.body,
                        height: 1.35,
                        color: body,
                        fontWeight: unread ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [who, if (at != null) _clock(at), if (e['ok'] == false) "didn't go through"].join(' · '),
                      style: TextStyle(fontSize: MimiType.caption, color: e['ok'] == false ? context.house.danger : faint),
                    ),
                  ],
                ),
              ),
              if (undo is Map && widget.owner)
                TextButton(
                  style: eventPanelLinkStyle(t, compact: true, house: context.house),
                  onPressed: () async {
                    await widget.onUndo(Map<String, dynamic>.from(undo));
                    _load();
                  },
                  child: const Text('Undo', style: TextStyle(fontSize: MimiType.rowLine)),
                )
              else if (row != null && row.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 4),
                  child: Icon(Icons.chevron_right, size: 18, color: faint),
                ),
            ],
          ),
        ),
      );
    }

    return EventPanelPage(
      title: 'Activity',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_coming.isNotEmpty) ...[
            const EventPanelSection('Coming up'),
            EventPanelCard(
              tokens: t,
              children: [
                for (final c in _coming)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
                    child: Row(
                      children: [
                        eventPanelIconDot(t, Icons.schedule, size: 32, house: context.house),
                        const SizedBox(width: 12),
                        Expanded(child: Text('${c['detail'] ?? ''}', style: TextStyle(fontSize: MimiType.body, height: 1.35, color: body))),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'Nothing has happened yet. What Mimi does, what your guests do and what reaches you all land here.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: MimiType.rowLine, color: muted, height: 1.45),
              ),
            ),
          for (final g in groups.entries) ...[
            EventPanelSection(g.key),
            EventPanelCard(tokens: t, indent: 58, children: [for (final e in g.value) entry(e)]),
          ],
        ],
      ),
    );
  }
}
