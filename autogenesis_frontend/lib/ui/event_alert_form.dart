import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../widgets/event_panel.dart';
import '../widgets/text_roles.dart';

class EventAlertForm extends StatefulWidget {
  const EventAlertForm({
    super.key,
    required this.svc,
    this.ruleId,
    this.email = false,
  });
  final int? ruleId;
  final bool email;
  final BuildChannelService svc;

  @override
  State<EventAlertForm> createState() => _EventAlertFormState();
}

class _EventAlertFormState extends State<EventAlertForm> {
  final _number = TextEditingController(text: '10');
  final _words = TextEditingController();
  String _condition = 'going';
  String? _error;
  Map<String, dynamic>? _preview;
  bool _busy = false;
  late bool _email = widget.email;
  static const _conditions = {
    'going': 'People going',
    'responded': 'Guests who answered',
    'headcount': 'Total headcount',
    'spots_left': 'Spots remaining',
    'day': 'Morning before the event',
    'describe': 'Describe another condition or action',
  };

  @override
  void dispose() {
    _number.dispose();
    _words.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Map<String, dynamic> response;
      if (_condition == 'describe') {
        final words = _words.text.trim();
        if (words.isEmpty)
          throw const FormatException('Describe what you want Mimi to watch.');
        response = await widget.svc.previewWatch(
          words,
          said: words,
          ruleId: widget.ruleId,
        );
      } else if (_condition == 'day') {
        response = await widget.svc.previewEventCondition({
          'kind': 'time',
          'anchor': 'day',
          'offset_days': -1,
          'at': '09:00',
        }, ruleId: widget.ruleId);
      } else {
        final value = int.tryParse(_number.text.trim());
        if (value == null || value < 0)
          throw const FormatException('Enter a whole number of zero or more.');
        response = await widget.svc.previewEventCondition({
          'kind': 'count',
          'fact': _condition,
          'op': _condition == 'spots_left' ? 'lte' : 'gte',
          'value': value,
        }, ruleId: widget.ruleId);
      }
      if (response['kind'] == 'edit_now')
        throw const FormatException(
          'Choose when this should happen, or open the page editor to change it now.',
        );
      if (mounted) setState(() => _preview = response);
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(Object e) =>
      e.toString().replaceFirst(RegExp(r'^(Exception|FormatException): '), '');

  Future<void> _save() async {
    final preview = _preview;
    if (preview == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (preview['kind'] == 'countdown_words') {
        final result = await widget.svc.wordsSet(
          preview['line'] as String,
          preview['words'] as String,
        );
        if (result.error != null) throw Exception(result.error);
      } else {
        await widget.svc.commitWatch(
          preview['token'] as String,
          channels: [if (_email) 'email'],
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on WatchPreviewExpired {
      if (mounted)
        setState(() {
          _preview = null;
          _error = 'Review the condition again before saving.';
        });
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final tokens = EventPanelScope.maybeOf(context)?.tokens;
    return EventPanelPage(
      title: 'Set up an alert or automation',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (preview == null) ...[
            const EventPanelSection('Watch for'),
            EventPanelChoice<String>(
              question: 'Watch for',
              value: _condition,
              tokens: tokens,
              options: [
                for (final entry in _conditions.entries)
                  PanelOption(entry.key, entry.value),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      _condition = value;
                      _error = null;
                    }),
            ),
            const SizedBox(height: 12),
            if (_condition == 'describe')
              TextField(
                controller: _words,
                enabled: !_busy,
                maxLines: 3,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'When should Mimi act, and what should happen?',
                ),
              )
            else if (_condition != 'day')
              TextField(
                controller: _number,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: _condition == 'spots_left'
                      ? 'At most'
                      : 'At least',
                ),
              ),
          ] else ...[
            Text(
              '${preview['sentence']}',
              style: roleStyle(TextRole.section, tokens: tokens),
            ),
            for (final key in ['detail', 'words', 'edit', 'warning'])
              if ((preview[key] ?? '').toString().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('${preview[key]}'),
                ),
            if (preview['already'] == true)
              const Text(
                'This is already true. The alert will watch for the next change.',
              ),
            if (preview['kind'] != 'countdown_words')
              EventPanelCard(
                children: [
                  EventPanelSwitchRow(
                    tokens: tokens,
                    title: 'Also notify me by email',
                    value: _email,
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _email = value),
                  ),
                ],
              ),
            TextButton(
              style: eventPanelLinkStyle(tokens),
              onPressed: _busy ? null : () => setState(() => _preview = null),
              child: const Text('Change condition'),
            ),
          ],
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 12),
          FilledButton(
            style: eventPanelPrimaryStyle(tokens),
            onPressed: _busy
                ? null
                : preview == null
                ? _review
                : _save,
            child: Text(preview == null ? 'Review' : 'Save'),
          ),
        ],
      ),
    );
  }
}
