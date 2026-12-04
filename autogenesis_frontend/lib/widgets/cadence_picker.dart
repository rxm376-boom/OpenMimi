// ROUNDS-PLAN §1 — the cadence picker: the platform's closed cadence
// grammar (Autogenesis.Cadence) as value rows. Emits exactly the strings the
// server admits — daily · weekly:<dow> · biweekly:<dow> · monthly:<1-28|last>
// · yearly:<mm-dd> — and nothing else, so intake, the create sheet and the
// Event details sheet all speak the same vocabulary. ROUND-DAY-PLAN added
// the two whose day changes each round: weekly:any · monthly:any. Used by the create
// sheet (WHEN = Repeats) and by the Event details sheet's When section.
//
// THE CONTROL FOLLOWS THE SHAPE OF THE QUESTION (DESIGN-SYSTEM pattern 3,
// UX-AUDIT-13 X2, Sep 27 2026). It was five kind chips, seven weekday chips, a
// "Changes each week" chip, a day-of-the-month dropdown and a yearly chip – and
// a second tap on the lit kind un-picked it, leaving a hidden "not set". Every
// question here has four answers or more, so each is a value row ("Repeats ·
// Weekly") that opens its list, in one card; an answer is changed, never
// taken back to nothing.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

class CadencePicker extends StatefulWidget {
  const CadencePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.compact = false,
    this.guessDay = true,
  });

  /// The current cadence string, or null for "not chosen yet".
  final String? value;
  final ValueChanged<String?> onChanged;
  final bool enabled;

  /// Compact hides the yearly option (the create sheet's sub-row).
  final bool compact;

  /// Whether picking Weekly, Every other week or Monthly fills in today's
  /// day. False on the create sheet (walk, Sep 22 2026): there the host has
  /// also written a sentence, and "thursdays at 7pm" plus a tap on Weekly
  /// built a Tuesday event – the guess went up as a declaration, and a
  /// declaration beats the sentence. Unguessed, the kind is emitted bare
  /// ("weekly") with no day picked, and the sheet sends no cadence until a
  /// day is picked, so the sentence fills it (`AI.effective_lifecycle/3`).
  final bool guessDay;

  /// A cadence the server's grammar admits – a bare kind from an unguessed
  /// picker ("weekly") is not one yet.
  static bool complete(String? cadence) =>
      cadence != null && (cadence == 'daily' || cadence.contains(':'));

  /// A human line for a cadence string, mirroring the server's describe/1.
  static String describe(String? cadence) {
    if (cadence == null || cadence.isEmpty) return '';
    final parts = cadence.split(':');
    String cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
    switch (parts[0]) {
      case 'daily':
        return 'Daily';
      case 'weekly':
        if (parts.length > 1 && parts[1] == 'any') return 'Weekly · day varies';
        return parts.length > 1 ? 'Weekly · ${cap(parts[1])}' : 'Weekly';
      case 'biweekly':
        return parts.length > 1 ? 'Every other week · ${cap(parts[1])}' : 'Every other week';
      case 'monthly':
        if (parts.length > 1 && parts[1] == 'last') return 'Monthly · last day';
        if (parts.length > 1 && parts[1] == 'any') return 'Monthly · day varies';
        return parts.length > 1 ? 'Monthly · the ${_ordinal(parts[1])}' : 'Monthly';
      case 'yearly':
        return parts.length > 1 ? 'Yearly · ${parts[1]}' : 'Yearly';
    }
    return cadence;
  }

  static String _ordinal(String n) {
    final i = int.tryParse(n) ?? 0;
    if (i % 100 >= 11 && i % 100 <= 13) return '${i}th';
    switch (i % 10) {
      case 1:
        return '${i}st';
      case 2:
        return '${i}nd';
      case 3:
        return '${i}rd';
    }
    return '${i}th';
  }

  /// Does this cadence leave each round's day open (ROUND-DAY-PLAN)?
  static bool floating(String? cadence) => cadence == 'weekly:any' || cadence == 'monthly:any';

  @override
  State<CadencePicker> createState() => _CadencePickerState();
}

class _CadencePickerState extends State<CadencePicker> {
  static const _dowTokens = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
  static const _dowNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  static const _kinds = <(String, String)>[
    ('daily', 'Daily'),
    ('weekly', 'Weekly'),
    ('biweekly', 'Every other week'),
    ('monthly', 'Monthly'),
    ('yearly', 'Yearly'),
  ];

  String get _kind {
    final v = widget.value;
    if (v == null || v.isEmpty) return '';
    return v.split(':').first;
  }

  String get _sub {
    final v = widget.value;
    if (v == null || !v.contains(':')) return '';
    return v.split(':')[1];
  }

  /// A new kind. Picking the one in force changes nothing – there is no
  /// "not set" to fall back to.
  void _setKind(String kind) {
    if (!widget.enabled || kind == _kind) return;
    switch (kind) {
      case 'daily':
        widget.onChanged('daily');
        break;
      case 'weekly':
      case 'biweekly':
        // Keep the weekday when switching between weekly shapes – and a week
        // whose day changes stays that way on weekly (every other week always
        // has a day).
        final dow = _dowTokens.contains(_sub)
            ? _sub
            : (kind == 'weekly' && _sub == 'any'
                ? 'any'
                : (widget.guessDay ? _dowTokens[(DateTime.now().weekday - 1) % 7] : null));
        widget.onChanged(dow == null ? kind : '$kind:$dow');
        break;
      case 'monthly':
        final day = int.tryParse(_sub) != null || _sub == 'last' || _sub == 'any'
            ? _sub
            : (widget.guessDay ? '${DateTime.now().day.clamp(1, 28)}' : null);
        widget.onChanged(day == null ? 'monthly' : 'monthly:$day');
        break;
      case 'yearly':
        final now = DateTime.now();
        final mmdd = RegExp(r'^\d{2}-\d{2}$').hasMatch(_sub)
            ? _sub
            : '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
        widget.onChanged('yearly:$mmdd');
        break;
    }
  }

  Future<void> _pickYearlyDate() async {
    final now = DateTime.now();
    final m = RegExp(r'^(\d{2})-(\d{2})$').firstMatch(_sub);
    final current = m == null ? null : DateTime(now.year, int.parse(m.group(1)!), int.parse(m.group(2)!));
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 2),
      helpText: 'Every year on',
    );
    if (picked == null) return;
    widget.onChanged('yearly:${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}');
  }

  String get _yearlyLabel {
    final m = RegExp(r'^(\d{2})-(\d{2})$').firstMatch(_sub);
    if (m == null) return '';
    final month = int.parse(m.group(1)!);
    if (month < 1 || month > 12) return _sub;
    return '${_months[month - 1]} ${int.parse(m.group(2)!)}';
  }

  String? get _weekdayLabel {
    if (_sub == 'any') return 'Changes each week';
    final i = _dowTokens.indexOf(_sub);
    return i < 0 ? null : _dowNames[i];
  }

  String? get _monthDayLabel {
    if (_sub == 'any') return 'Changes each month';
    if (_sub == 'last') return 'The last day';
    return int.tryParse(_sub) == null ? null : 'The ${CadencePicker._ordinal(_sub)}';
  }

  @override
  Widget build(BuildContext context) {
    final DesignTokens? t = EventPanelScope.maybeOf(context)?.tokens;
    final platform = t == null;
    final kind = _kind;
    final kinds = [for (final k in _kinds) if (!widget.compact || k.$1 != 'yearly' || kind == 'yearly') k];
    String? kindLabel;
    for (final k in _kinds) {
      if (k.$1 == kind) kindLabel = k.$2;
    }

    // A day still to pick says so in the heads-up colour, as the Details
    // page's missing answers do.
    Widget row({
      required Key key,
      required IconData icon,
      required String title,
      required String? answer,
      required String missing,
      required VoidCallback onTap,
    }) =>
        EventPanelRow(
          key: key,
          tokens: t,
          platform: platform,
          icon: icon,
          title: title,
          subtitle: answer ?? missing,
          subtitleColor: answer == null ? context.house.headsUp : null,
          onTap: widget.enabled ? onTap : null,
        );

    return EventPanelCard(
      tokens: t,
      platform: platform,
      children: [
        row(
          key: const ValueKey('cadence-kind'),
          icon: Icons.event_repeat_outlined,
          title: 'Repeats',
          answer: kindLabel,
          missing: 'Pick how often',
          onTap: () => pickPanelOption<String>(
            context,
            question: 'How often',
            value: kind.isEmpty ? null : kind,
            tokens: t,
            options: [
              for (final k in kinds) PanelOption(k.$1, k.$2, key: ValueKey('cadence-kind-${k.$1}')),
            ],
            onPicked: _setKind,
          ),
        ),
        if (kind == 'weekly' || kind == 'biweekly')
          row(
            key: const ValueKey('cadence-weekday'),
            icon: Icons.calendar_view_week_outlined,
            title: 'Day',
            answer: _weekdayLabel,
            missing: 'Pick a day',
            onTap: () => pickPanelOption<String>(
              context,
              question: kind == 'weekly' ? 'Every week on' : 'Every other week on',
              value: _sub.isEmpty ? null : _sub,
              tokens: t,
              options: [
                for (var i = 0; i < 7; i++)
                  PanelOption(_dowTokens[i], _dowNames[i], key: ValueKey('cadence-day-${_dowTokens[i]}')),
                // ROUND-DAY-PLAN: every week, on whichever night – set (or
                // voted on) each time.
                if (kind == 'weekly')
                  const PanelOption(
                    'any',
                    'Changes each week',
                    meaning: "You set each week's day – or let everyone vote on it.",
                    key: ValueKey('cadence-day-any'),
                  ),
              ],
              onPicked: (d) => widget.onChanged('$kind:$d'),
            ),
          ),
        if (kind == 'monthly')
          row(
            key: const ValueKey('cadence-month-day'),
            icon: Icons.calendar_month_outlined,
            title: 'Day of the month',
            answer: _monthDayLabel,
            missing: 'Pick a day',
            onTap: () => pickPanelOption<String>(
              context,
              question: 'Every month on',
              value: _sub.isEmpty ? null : _sub,
              tokens: t,
              options: [
                const PanelOption(
                  'any',
                  'Changes each month',
                  meaning: "You set each month's day – or let everyone vote on it.",
                  key: ValueKey('cadence-month-any'),
                ),
                for (var d = 1; d <= 28; d++)
                  PanelOption('$d', 'The ${CadencePicker._ordinal('$d')}', key: ValueKey('cadence-month-$d')),
                const PanelOption('last', 'The last day', key: ValueKey('cadence-month-last')),
              ],
              onPicked: (d) => widget.onChanged('monthly:$d'),
            ),
          ),
        if (kind == 'yearly')
          row(
            key: const ValueKey('cadence-yearly'),
            icon: Icons.cake_outlined,
            title: 'Every year on',
            answer: _yearlyLabel.isEmpty ? null : _yearlyLabel,
            missing: 'Pick the day',
            onTap: _pickYearlyDate,
          ),
      ],
    );
  }
}
