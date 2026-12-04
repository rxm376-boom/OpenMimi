part of '../host_desk_sheet.dart';

// Shared panel styling and the "When Mimi asks" sheet (ASKING-PLAN).
// Split out of host_desk_sheet.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in host_desk_sheet.dart.

// ── the house shapes for the desk's own panels ────────────────────────────
//
// The asking sheet and the approvals always open inside the event panel, so
// they read the panel's palette like every other page there. The same shapes
// as the desk above: the main action a stadium in the event's accent,
// everyday actions a stadium on its quiet ground.

DesignTokens _panelTokens(BuildContext context) =>
    EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);

ButtonStyle _panelPrimaryStyle(DesignTokens t, {double height = 48}) => FilledButton.styleFrom(
      backgroundColor: t.accent,
      foregroundColor: t.onAccent,
      disabledBackgroundColor: eventPanelGround(t),
      disabledForegroundColor: t.textFaint,
      elevation: 0,
      shape: const StadiumBorder(),
      minimumSize: Size(0, height),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      textStyle: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800),
    );

Widget _panelPill(DesignTokens t, IconData icon, String label, VoidCallback? onTap) => FilledButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 15),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: eventPanelGround(t),
        foregroundColor: eventPanelInk(t),
        disabledBackgroundColor: eventPanelGround(t),
        disabledForegroundColor: t.textFaint,
        elevation: 0,
        shape: const StadiumBorder(),
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: const TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w800),
      ),
    );

// (The nudge composer that stood here – a second one-way composer with its
// own audience list and a model draft on every open – is gone: every row
// opens "Message people", the one composer. MESSAGES-PLAN, Sep 25 2026.)

// ── When Mimi asks (ASKING-PLAN, Sep 25 2026) ─────────────────────────────
//
// The asks to whoever hasn't answered are ON by default – the jobs screen's
// switch is the on/off. This sheet is the host's hand on the TIMING: the days
// that fit this event (the server works them out, `AskSchedule`), each one
// switchable and movable, and the words one tap away in the words sheet. It
// replaced "Let Mimi chase" – one approved wording, a model draft and three
// fixed moments – so there is nothing to approve and no model call.

Future<void> showAskingSheet(BuildContext context, BuildChannelService svc) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => _AskingSheet(svc: svc),
  );
}

class _AskingSheet extends StatefulWidget {
  const _AskingSheet({required this.svc});
  final BuildChannelService svc;

  @override
  State<_AskingSheet> createState() => _AskingSheetState();
}

class _AskingSheetState extends State<_AskingSheet> {
  bool _saving = false;

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Map<String, dynamic>? get _sheet {
    final a = widget.svc.desk?['asking'];
    final s = a is Map ? a['sheet'] : null;
    return s is Map ? Map<String, dynamic>.from(s) : null;
  }

  List<Map<String, dynamic>> get _moments {
    final m = _sheet?['moments'];
    return m is List ? m.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  bool get _vote => '${_sheet?['kind'] ?? ''}' == 'vote';

  /// The event's only question is the place (owner, Sep 25 2026).
  bool get _place => '${_sheet?['kind'] ?? ''}' == 'place';

  /// A place vote is open beside the event's own question: it asks on the
  /// same days.
  bool get _placeToo => _sheet?['place'] == true;

  Future<void> _change(Map<String, dynamic> params) async {
    if (_saving) return;
    setState(() => _saving = true);
    final err = await widget.svc.setAsking(params);
    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
  }

  void _toggle(String moment, bool on) {
    final off = _moments.where((m) => m['on'] != true && m['date'] != null).map((m) => '${m['moment']}').toSet();
    on ? off.remove(moment) : off.add(moment);
    _change({'off': off.toList()});
  }

  Future<void> _pickDay(Map<String, dynamic> m) async {
    final start = DateTime.tryParse('${_sheet?['start'] ?? ''}');
    final by = DateTime.tryParse('${_sheet?['answer_by'] ?? ''}');
    final current = DateTime.tryParse('${m['date'] ?? ''}');
    if (start == null || current == null) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final afterStart = start.add(const Duration(days: 1));
    final first = afterStart.isAfter(today) ? afterStart : today;
    final last = by != null ? by.subtract(const Duration(days: 1)) : start.add(const Duration(days: 60));
    if (last.isBefore(first)) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isBefore(first) ? first : (current.isAfter(last) ? last : current),
      firstDate: first,
      lastDate: last,
      helpText: 'Ask on',
    );
    if (picked == null || !mounted) return;
    // UX-AUDIT-12 M2: and its time of day – every timing is the host's.
    final minute = m['minute'] is int ? m['minute'] as int : 600;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      helpText: 'Ask at',
    );
    if (!mounted) return;
    final iso = '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    _change({'moment': '${m['moment']}', 'date': iso, if (time != null) 'minute': time.hour * 60 + time.minute});
  }

  String _day(String? iso, [Object? minute]) {
    final d = DateTime.tryParse(iso ?? '');
    if (d == null) return '';
    final day = '${_weekdays[d.weekday - 1]}, ${_months[d.month - 1]} ${d.day}';
    if (minute is! int) return day;
    final h = minute ~/ 60, mm = minute % 60;
    final clock = '${h % 12 == 0 ? 12 : h % 12}${mm == 0 ? '' : ':${mm.toString().padLeft(2, '0')}'} ${h < 12 ? 'AM' : 'PM'}';
    return '$day, $clock';
  }

  String _label(String moment) => switch (moment) {
        'early' => 'Early on',
        'halfway' => 'Halfway',
        'last' => _vote || _place ? 'The last ask' : 'The last call',
        _ => moment,
      };

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.svc,
      builder: (context, _) {
        final t = _panelTokens(context);
        final muted = t.textMuted;
        final sheet = _sheet;
        final by = _day(sheet?['answer_by'] as String?);

        return EventPanelPage(
          title: 'When Mimi asks',
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _place
                    ? "While the group picks the place, Mimi asks whoever hasn't voted on it – on days that fit this event."
                    : _vote
                        ? "While the group picks a day, Mimi asks whoever hasn't voted – on days that fit this event."
                        : "Mimi asks whoever hasn't answered – on days that fit this event${by.isNotEmpty ? ', before answers close on $by' : ''}.",
                style: TextStyle(fontSize: MimiType.rowLine, color: muted, height: 1.4),
              ),
              const SizedBox(height: 10),
              const EventPanelSection('When'),
              if (sheet == null)
                EventPanelCard(
                  divided: false,
                  padding: const EdgeInsets.all(14),
                  children: [
                    Text(
                      'Mimi starts once guests have the invitation – the days show here then.',
                      style: TextStyle(fontSize: MimiType.body, color: t.text, height: 1.4),
                    ),
                  ],
                )
              else
                EventPanelCard(
                  indent: 14,
                  children: [for (final m in _moments) _momentRow(t, m)],
                ),
              const SizedBox(height: 8),
              Text(
                _vote || _place
                    ? "Only to people who haven't voted. Stops the moment they do. Never more than two a week per person."
                    : "Only to people who haven't answered – the maybes get the last call too. Stops the moment they answer. Never more than two a week per person.",
                style: TextStyle(fontSize: MimiType.rowLine, color: muted, height: 1.4),
              ),
              if (_placeToo) ...[
                const SizedBox(height: 6),
                Text(
                  "While the group picks the place, whoever hasn't voted on it is asked on these days too – one message for anyone owed both.",
                  style: TextStyle(fontSize: MimiType.rowLine, color: muted, height: 1.4),
                ),
              ],
              const SizedBox(height: 14),
              const EventPanelSection('What they get'),
              EventPanelCard(
                indent: 0,
                children: [
                  EventPanelRow(
                    title: 'Read and change the words',
                    onTap: () => showWordsSheet(context, widget.svc, rowId: 'arc', title: 'The countdown'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _momentRow(DesignTokens t, Map<String, dynamic> m) {
    final moment = '${m['moment']}';
    final date = m['date'] as String?;
    final available = date != null;
    final on = m['on'] == true;
    final past = m['past'] == true;
    final placed = m['placed'] == true;
    final enabled = available && !past && !_saving && widget.svc.isHost;

    // A SETTING ROW (patterns 3 and 6, Sep 27 2026): the moment and its day
    // on the left, the switch on the right; tapping the row moves the day.
    // It was a hand-drawn round check on the left and a date button on the
    // right – two controls on one row.
    return InkWell(
      key: ValueKey('asks-moment-$moment'),
      onTap: available && enabled && on ? () => _pickDay(m) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_label(moment), style: roleStyle(TextRole.rowTitle, tokens: t, color: available ? t.text : t.textFaint, house: context.house)),
                  if (!available)
                    Text('${m['why_not'] ?? ''}', style: roleStyle(TextRole.rowLine, tokens: t, color: t.textFaint, house: context.house))
                  else ...[
                    Text(
                      past ? 'Already asked · ${_day(date, m['minute'])}' : _day(date, m['minute']),
                      style: roleStyle(TextRole.rowLine, tokens: t, color: on && !past ? t.textMuted : t.textFaint, house: context.house),
                    ),
                    if (placed && !past)
                      TextButton(
                        style: eventPanelLinkStyle(t, compact: true, padding: EdgeInsets.zero, house: context.house),
                        onPressed: enabled ? () => _change({'moment': moment, 'reset': true}) : null,
                        child: const Text("You moved this · Back to Mimi's day and time"),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Semantics(
              label: _label(moment),
              toggled: on,
              child: MimiToggle(value: on, onChanged: enabled ? (v) => _toggle(moment, v) : null, tokens: t),
            ),
          ],
        ),
      ),
    );
  }
}
