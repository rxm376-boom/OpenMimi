import 'package:flutter/material.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/text_roles.dart';
import '../widgets/house_palette.dart';

/// Keeps the event name on screen while saving or signing in.
class BlankEventForm extends StatefulWidget {
  const BlankEventForm({
    super.key,
    required this.onCreate,
    this.initialTitle = '',
    this.initialError,
  });

  final Future<void> Function(String title) onCreate;
  final String initialTitle;
  final String? initialError;

  @override
  State<BlankEventForm> createState() => _BlankEventFormState();
}

class _BlankEventFormState extends State<BlankEventForm> {
  late final _title = TextEditingController(text: widget.initialTitle);
  bool _busy = false;
  late String? _error = widget.initialError;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await action();
    } catch (e) {
      if (mounted)
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MimiScreen(
    title: 'Start a blank event',
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: MimiSpace.lg),
            children: [
              TextField(
                controller: _title,
                autofocus: true,
                enabled: !_busy,
                maxLength: 120,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(labelText: 'Event name'),
                onSubmitted: (text) {
                  if (text.trim().isNotEmpty)
                    _run(() => widget.onCreate(text.trim()));
                },
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: roleStyle(
                    TextRole.body,
                    house: context.house,
                    color: context.house.danger,
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    footer: Align(
      alignment: Alignment.centerRight,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _title,
        builder: (context, value, _) => MimiPrimaryButton(
          onPressed: _busy || value.text.trim().isEmpty
              ? null
              : () => _run(() => widget.onCreate(value.text.trim())),
          label: 'Create event',
          large: true,
        ),
      ),
    ),
  );
}
