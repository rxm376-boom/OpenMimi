// ROUNDS-PLAN §1 — "Set the next one": the host's inline editor behind the
// NextUp block. One small sheet for the three facts the platform owns about
// the next occurrence — the date (a series' moved next meeting, a dated
// event's date), the time, the place —
// written through the guarded
// set_when / set_event_details paths so every reader (rail, countdown,
// reminders, .ics, rollover) follows. Nothing here touches page state.
//
// NOT REACHED since Sep 27 2026 (UX-AUDIT-13, pattern 8): the NextUp block's
// edit opens Settings, which holds every field here (the date, back to the
// usual day, the last day, the past-day choices, the time, the place and
// address). Kept as plumbing – hidden, not deleted.

import 'package:flutter/material.dart';

import '../models/build.dart' show Build;
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_panel_theme.dart';
import 'setup_facts_block.dart' show confirmVoteRemoval;
import 'time_shape_flows.dart';
import 'mimi_ui.dart';

Future<void> showNextUpEditor(BuildContext context, BuildChannelService svc) {
  return showDialog<void>(
    context: context,
    builder: (_) => MimiPanelTheme(child: _NextUpEditor(svc: svc)),
  );
}

class _NextUpEditor extends StatefulWidget {
  const _NextUpEditor({required this.svc});
  final BuildChannelService svc;

  @override
  State<_NextUpEditor> createState() => _NextUpEditorState();
}

class _NextUpEditorState extends State<_NextUpEditor> {
  late final TextEditingController _place;
  late final TextEditingController _address;
  DateTime? _date;
  bool _backToUsual = false;
  // MULTIDAY-PLAN §1: a dated event's LAST day, and the host taking it back
  // to one day. The same pair Settings has.
  DateTime? _lastDay;
  bool _oneDay = false;
  TimeOfDay? _start;
  TimeOfDay? _end;
  bool _saving = false;

  String get _lifecycle => widget.svc.build?['lifecycle']?.toString() ?? '';
  bool get _recurring => _lifecycle == 'recurring';

  // `_goal` WAS HERE, and with it a whole second arm of this editor: a
  // "The deadline" title, a "No deadline" chip, and the sentence "a drive
  // runs to its target, so a deadline is optional". All gone with the `goal`
  // shape (UX-AUDIT-9, Sep 20 2026) — an event picks its DAY here, and every
  // remaining shape has one.
  String get _cadence => widget.svc.build?['lifecycle_label']?.toString() ?? '';
  bool get _moved => widget.svc.build?['next_is_override'] == true;

  @override
  void initState() {
    super.initState();
    final d = widget.svc.eventDetails;
    final loc = d['location'];
    _place = TextEditingController(text: loc is Map ? '${loc['name'] ?? ''}' : '');
    _address = TextEditingController(text: loc is Map ? '${loc['address'] ?? ''}' : '');
    _date = DateTime.tryParse(widget.svc.build?['lifecycle_next']?.toString() ?? '');
    _lastDay = _lifecycle == 'dated' ? DateTime.tryParse(_currentEnd) : null;
    _start = _parseTime(d['start_time']?.toString());
    _end = _parseTime(d['end_time']?.toString());
    if (_lifecycle == 'dated' && _passedLocally) _loadShapeOptions();
  }

  // TIME-SHAPE-PLAN §3 — THE DAY ALREADY HAPPENED. A one-day event's date is
  // what its memories are about, so once the day has passed it does not move
  // (unless it was added as a past event): the date control offers "Run it
  // again" and "Make it repeat" instead, the same two Settings offers.
  ShapeOptions? _shape;
  bool _shapeLoading = false;

  // MULTIDAY-PLAN §2: "passed" is the platform's `over`, through the rule
  // the rail reads – day two of a weekend away is not a day gone by, and its
  // editor must not offer "Run it again" in place of the date.
  bool get _passedLocally {
    final b = widget.svc.build;
    final last = _currentEnd;
    return Build.dayIsOver(
      over: b?['over'] is bool ? b!['over'] as bool : null,
      first: DateTime.tryParse(b?['lifecycle_next']?.toString() ?? ''),
      last: last.isEmpty ? null : DateTime.tryParse(last),
    );
  }

  /// The last day the event holds now: the server's `last_day` ("" for one
  /// day).
  String get _currentEnd => widget.svc.build?['last_day']?.toString() ?? '';

  /// The longest a dated event runs, first day to last inclusive – the
  /// server's `Build.max_span_days`.
  static const _maxSpanDays = 62;

  static int _dayCount(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;

  Future<void> _pickLastDay() async {
    final first = _date;
    if (first == null) return;
    // NOT CLAMPED TO TODAY (the facts sheet's rule): an event recorded after
    // it happened still ran the days it ran. Clamping put `earliest` after
    // `latest` for a first day in the past, so the tap did nothing at all.
    final earliest = DateTime(first.year, first.month, first.day + 1);
    final latest = DateTime(first.year, first.month, first.day + _maxSpanDays - 1);
    var initial = (_oneDay ? null : _lastDay) ?? DateTime(first.year, first.month, first.day + 2);
    if (initial.isBefore(earliest)) initial = earliest;
    if (initial.isAfter(latest)) initial = latest;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: earliest,
      lastDate: latest,
      helpText: 'The last day is',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _lastDay = picked;
      _oneDay = false;
    });
  }

  /// Before the server answers, a day before today reads as passed, so the
  /// picker never offers a move that would be refused.
  bool get _dayLocked => _lifecycle == 'dated' && (_shape?.dayPassed ?? _passedLocally);

  Future<void> _loadShapeOptions() async {
    _shapeLoading = true;
    final m = await widget.svc.shapeOptions();
    if (!mounted) return;
    setState(() {
      _shape = ShapeOptions.from(m);
      _shapeLoading = false;
    });
  }

  Future<void> _runItAgain() async {
    final close = Navigator.of(context).pop;
    await runItAgainFlow(
      context,
      widget.svc,
      shape: 'dated',
      options: _shape,
      door: 'next_up',
      close: () => close(),
      onBusy: (busy) {
        if (mounted) setState(() => _saving = busy);
      },
    );
  }

  Future<void> _makeItRepeat() async {
    final shape = _shape;
    if (shape == null) return;
    final nav = Navigator.of(context);
    final changed = await changeShapeFlow(context, widget.svc, shape, 'recurring');
    if (changed && mounted) nav.pop();
  }

  List<Widget> _pastDayChoices() {
    if (_shape == null && _shapeLoading) {
      return const [LinearProgressIndicator(minHeight: 2)];
    }
    final day = widget.svc.build?['lifecycle_next']?.toString() ?? '';
    final owner = widget.svc.isOwner;
    return [
      Text(
        day.isEmpty ? 'The day already happened.' : '${longDay(day)} already happened.',
        style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 4),
      const Text(
        'Its date stays what its memories are about. To go again, run it again on a new day – or make it a regular thing, and this day becomes the first round.',
        style: TextStyle(fontSize: MimiType.caption, color: Colors.black54),
      ),
      const SizedBox(height: 8),
      if (owner)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ActionChip(
              avatar: const Icon(Icons.copy_all_outlined, size: 15),
              label: const Text('Run it again'),
              onPressed: _saving ? null : _runItAgain,
            ),
            if (_shape?.move('recurring') == 'in_place')
              ActionChip(
                avatar: const Icon(Icons.event_repeat_outlined, size: 15),
                label: const Text('Make it repeat'),
                onPressed: _saving ? null : _makeItRepeat,
              ),
          ],
        ),
    ];
  }

  @override
  void dispose() {
    _place.dispose();
    _address.dispose();
    super.dispose();
  }

  TimeOfDay? _parseTime(String? hhmm) {
    if (hhmm == null || hhmm.isEmpty) return null;
    final parts = hhmm.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  String _hhmm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _pretty(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: (_date != null && !_date!.isBefore(DateTime(now.year, now.month, now.day))) ? _date! : now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365 * 2)),
      helpText: _recurring ? 'The next one is on' : 'It happens on',
    );
    if (picked == null || !mounted) return;
    setState(() {
      // A moved first day carries the last day (`Occurrence.carried_end`),
      // shown before Save.
      final before = _date;
      final end = _lastDay;
      if (_lifecycle == 'dated' && before != null && end != null && !_oneDay) {
        final length = _dayCount(before, end);
        _lastDay = DateTime(picked.year, picked.month, picked.day + length);
      }
      _date = picked;
      _backToUsual = false;
    });
  }

  Future<void> _pickTime(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start
          ? (_start ?? const TimeOfDay(hour: 19, minute: 0))
          : (_end ?? _start ?? const TimeOfDay(hour: 21, minute: 0)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final svc = widget.svc;

    String? err;
    final currentNext = svc.build?['lifecycle_next']?.toString() ?? '';
    if (_recurring) {
      if (_backToUsual) {
        err = await svc.setWhen(nextDate: '');
      } else if (_date != null && _iso(_date!) != currentNext) {
        err = await svc.setWhen(nextDate: _iso(_date!));
      }
    } else if (_lifecycle == 'dated' && !_dayLocked && _date != null) {
      var declined = false;
      if (_iso(_date!) != currentNext) {
        // Through the one fact writer, which refuses to move a day that has
        // already happened (TIME-SHAPE-PLAN §1) – Settings saves the same
        // way. It carries a last day along (MULTIDAY-PLAN §1).
        final r = await svc.applyFactChange(
          {'date': _iso(_date!)},
          confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
          door: 'next_up',
        );
        declined = r['code'] == 'declined';
        if (r['ok'] != true && !declined) {
          err = '${r['message'] ?? "Couldn't save the date."}';
        }
      }
      // The last day, only when it changed ("" = one day again), and never
      // after a declined move – its carried end belongs to a date that did
      // not happen.
      if (err == null && !declined) {
        final wantEnd = (_oneDay || _lastDay == null) ? '' : _iso(_lastDay!);
        if (wantEnd != _currentEnd) err = await svc.setWhen(endsOn: wantEnd);
      }
    }

    if (err == null) {
      final d = svc.eventDetails;
      final loc = d['location'];
      final oldPlace = loc is Map ? '${loc['name'] ?? ''}' : '';
      final oldAddress = loc is Map ? '${loc['address'] ?? ''}' : '';
      final newStart = _start == null ? '' : _hhmm(_start!);
      final newEnd = _end == null ? '' : _hhmm(_end!);
      final changed = newStart != (d['start_time']?.toString() ?? '') ||
          newEnd != (d['end_time']?.toString() ?? '') ||
          _place.text.trim() != oldPlace ||
          _address.text.trim() != oldAddress;
      if (changed) {
        err = await svc.setEventDetails({
          'start_time': newStart,
          'end_time': newEnd,
          'location': (_place.text.trim().isEmpty && _address.text.trim().isEmpty)
              ? ''
              : {
                  if (_place.text.trim().isNotEmpty) 'name': _place.text.trim(),
                  if (_address.text.trim().isNotEmpty) 'address': _address.text.trim(),
                },
        });
      }
    }

    if (!mounted) return;
    setState(() => _saving = false);
    if (err == null) {
      nav.pop();
      messenger.showSnackBarCapped(SnackBar(
        content: Text(_recurring
            ? 'The next one is set – everyone\'s reminders follow it.'
            : 'Date saved – reminders follow it.'),
      ));
    } else {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateLabel = _backToUsual
        ? 'Back to the usual day'
        : _date == null
            ? (_recurring ? 'Pick the next date' : 'Pick the date')
            : _pretty(_date!);

    return AlertDialog(
      title: Text(_recurring ? 'Set the next one' : 'When it happens'),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      content: SizedBox(
        width: 400,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(
              _recurring
                  ? (_cadence.isNotEmpty
                      ? 'Usually $_cadence. Moving one meeting leaves the rhythm alone – the reminders, the calendar file and the reset all follow the date you pick.'
                      : 'The reminders, the calendar file and the reset all follow the date you pick.')
                  : 'The reminders, the calendar file and the countdown all follow this.',
              style: const TextStyle(fontSize: MimiType.caption, color: Colors.black54),
            ),
            const SizedBox(height: 12),
            if (_dayLocked)
              ..._pastDayChoices()
            else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.event_outlined, size: 15),
                  label: Text(dateLabel),
                  onPressed: _saving ? null : _pickDate,
                ),
                if (_recurring && (_moved || (_date != null && !_backToUsual)))
                  ActionChip(
                    avatar: const Icon(Icons.undo, size: 15),
                    label: const Text('Usual day'),
                    onPressed: _saving || _backToUsual ? null : () => setState(() => _backToUsual = true),
                  ),
                // MULTIDAY-PLAN §1: the last day of a dated event, in the
                // same row as its first – set, change, or back to one day.
                if (_lifecycle == 'dated')
                  ActionChip(
                    avatar: const Icon(Icons.last_page, size: 15),
                    label: Text(_lastDay != null && !_oneDay
                        ? 'Last day ${_pretty(_lastDay!)}'
                        : 'Set a last day'),
                    onPressed: _saving || _date == null ? null : _pickLastDay,
                  ),
                if (_lifecycle == 'dated' && _lastDay != null && !_oneDay)
                  ActionChip(
                    avatar: const Icon(Icons.close, size: 15),
                    label: const Text('Just one day'),
                    onPressed: _saving ? null : () => setState(() => _oneDay = true),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.schedule, size: 15),
                  label: Text(_start == null ? 'Start time' : 'Starts ${_start!.format(context)}'),
                  onPressed: _saving ? null : () => _pickTime(true),
                ),
                if (_start != null)
                  ActionChip(
                    avatar: const Icon(Icons.schedule_outlined, size: 15),
                    label: Text(_end == null ? 'End time' : 'Ends ${_end!.format(context)}'),
                    onPressed: _saving ? null : () => _pickTime(false),
                  ),
                if (_start != null)
                  ActionChip(
                    avatar: const Icon(Icons.close, size: 15),
                    label: const Text('Clear time'),
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _start = null;
                              _end = null;
                            }),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _place,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Where',
                isDense: true,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.place_outlined, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _address,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Address (optional – shown per your guest privacy setting)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    );
  }
}
