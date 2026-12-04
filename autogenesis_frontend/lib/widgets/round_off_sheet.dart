// ROUND-DAY-PLAN §1 — "Call off one of them": the static door for calling
// off ONE round of a series while it carries on. Ask Mimi's card on the desk
// is the other door; both end in the same `round_off` write.
//
// The host sees the words guests will get before the tap, can change them,
// and the tap sends exactly what is on the screen. A round that already
// happened (the host forgot) can be marked off too – nobody is sent anything
// then, and the page says so.

import 'dart:async';

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// What a call-off did, in the words of its confirmation – from the reply's
/// reach, never assumed. Both doors (this sheet and Ask Mimi's card) say it.
String roundOffDoneLine(BuildChannelService svc, {required bool ahead}) {
  if (!ahead) return 'Marked as called off – nobody was sent anything';
  if (svc.lastRoundOffReached == 0) return 'Called off – nobody else is on it yet, so nobody was sent anything';
  if (svc.lastRoundOffTold == false) return "Called off – Mimi couldn't tell everyone, so let them know yourself";
  return 'Called off – everyone on it has been told';
}

Future<bool?> showRoundOffSheet(BuildContext context, BuildChannelService svc) {
  return showEventPanel<bool>(
    context: context,
    builder: (_) => RoundOffPage(svc: svc),
  );
}

class RoundOffPage extends StatefulWidget {
  const RoundOffPage({super.key, required this.svc});
  final BuildChannelService svc;

  @override
  State<RoundOffPage> createState() => _RoundOffPageState();
}

class _RoundOffPageState extends State<RoundOffPage> {
  final _note = TextEditingController();

  /// The why field, opened from its "Add why" row.
  bool _whyOpen = false;
  final _text = TextEditingController();

  /// The day being called off, as the server read it. null until the first
  /// preview answers (the next one, or this round).
  String? _day;
  String _when = 'ahead';
  String? _error;
  bool _loading = true;
  bool _sending = false;

  /// The host changed the words by hand – a new note or day must not
  /// overwrite them.
  bool _edited = false;
  String _lastDraft = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _note.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load({String? date}) async {
    setState(() => _loading = true);
    final r = await widget.svc.roundOffPreview(date: date ?? _day, note: _note.text);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r is Map<String, dynamic>) {
        _error = null;
        _day = r['day']?.toString();
        _when = r['when']?.toString() ?? 'ahead';
        final draft = r['text']?.toString() ?? '';
        if (!_edited || _text.text == _lastDraft) {
          _text.text = draft;
          _edited = false;
        }
        _lastDraft = draft;
      } else {
        _error = '$r';
      }
    });
  }

  void _noteChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _load();
    });
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = DateTime.tryParse(_day ?? '') ?? today;
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isBefore(today.subtract(const Duration(days: 7))) ? today : current,
      // A week back: the host who forgot to call the last one off.
      firstDate: today.subtract(const Duration(days: 7)),
      lastDate: today.add(const Duration(days: 365)),
      helpText: 'Which one is off?',
    );
    if (picked == null) return;
    final iso = '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    await _load(date: iso);
  }

  Future<void> _send() async {
    if (_sending || _day == null) return;
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.of(context);
    final pop = EventPanel.popper(context);
    final err = await widget.svc.callOffRound(
      date: _day,
      note: _note.text,
      text: _when == 'ahead' ? _text.text : null,
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (err != null) {
      messenger.showSnackBar(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }
    messenger.showSnackBar(SnackBar(
      content: Text(roundOffDoneLine(widget.svc, ahead: _when == 'ahead')),
    ));
    pop(true);
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  String _pretty(String? iso) {
    final d = DateTime.tryParse(iso ?? '');
    if (d == null) return 'The next one';
    return '${_days[d.weekday - 1]}, ${_months[d.month - 1]} ${d.day}';
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    final muted = TextStyle(fontSize: MimiType.caption, color: t.textMuted);
    final ahead = _when == 'ahead';

    return EventPanelPage(
      title: 'Call off one of them',
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton(
            style: eventPanelPrimaryStyle(t, house: context.house),
            onPressed: _loading || _sending || _error != null || _day == null ? null : _send,
            child: Text(_sending ? 'Calling it off…' : (ahead ? 'Call it off and tell everyone' : 'Mark it as called off')),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ahead
                ? 'The series carries on. Everyone on it is told, and the record shows this one didn\'t happen.'
                : 'The series carries on. The record shows this one didn\'t happen.',
            style: muted,
          ),
          const EventPanelSection('Which one'),
          // A VALUE is a row that opens its picker (pattern 4, UX-AUDIT-13
          // X4) – it was an action chip.
          EventPanelCard(
            children: [
              EventPanelRow(
                key: const ValueKey('round-off-day'),
                icon: Icons.event_busy_outlined,
                title: _pretty(_day),
                subtitle: 'Tap to pick another',
                onTap: _sending ? null : _pickDay,
                trailing: _loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null,
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(_error!, style: TextStyle(fontSize: MimiType.rowLine, color: t.toneColor('danger'))),
          ],
          const EventPanelSection('Why'),
          // OPTIONAL INPUT STAYS CLOSED (pattern 4) behind its "Add …" row
          // until wanted – it was an always-open "Optional" field.
          if (!_whyOpen && _note.text.trim().isEmpty)
            EventPanelCard(
              children: [
                EventPanelRow.add(
                  key: const ValueKey('round-off-add-why'),
                  title: 'Add why',
                  subtitle: 'Kitchen’s closed, rained out… kept on the record beside the day',
                  onTap: _sending ? null : () => setState(() => _whyOpen = true),
                ),
              ],
            )
          else ...[
            TextField(
              controller: _note,
              enabled: !_sending,
              autofocus: _whyOpen,
              maxLength: 300,
              onChanged: _noteChanged,
              decoration: const InputDecoration(
                hintText: 'Kitchen\'s closed, rained out…',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            Text('Kept on the record beside the day.', style: muted),
          ],
          const EventPanelSection('What everyone gets'),
          if (ahead) ...[
            TextField(
              controller: _text,
              enabled: !_sending && !_loading,
              minLines: 2,
              maxLines: 6,
              onChanged: (_) => _edited = true,
              decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 4),
            Text('Sent exactly as it reads here, by push and email.', style: muted),
          ] else
            Text(
              'Nothing – that day has been and gone. It\'s marked as called off, and it stops counting as one of the rounds.',
              style: TextStyle(fontSize: MimiType.body, color: t.text),
            ),
        ],
      ),
    );
  }
}
