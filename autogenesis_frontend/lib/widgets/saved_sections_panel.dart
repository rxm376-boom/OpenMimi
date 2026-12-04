import 'package:flutter/material.dart';

import 'event_panel.dart';
import 'mimi_ui.dart';

String _message(Object error) =>
    error.toString().replaceFirst(RegExp(r'^Exception: '), '');

class SaveSectionPanel extends StatefulWidget {
  const SaveSectionPanel({super.key, required this.save});
  final Future<void> Function(String name) save;

  @override
  State<SaveSectionPanel> createState() => _SaveSectionPanelState();
}

class _SaveSectionPanelState extends State<SaveSectionPanel> {
  String _name = '';
  String? _error;
  bool _busy = false;

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final pop = EventPanel.popper(context);
    try {
      await widget.save(_name.trim());
      if (mounted) pop();
    } catch (e) {
      if (mounted)
        setState(() {
          _busy = false;
          _error = _message(e);
        });
    }
  }

  @override
  Widget build(BuildContext context) => EventPanelPage(
    title: 'Save section',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Keep this part of your page in your private library to use at another event.',
        ),
        const SizedBox(height: 16),
        TextField(
          maxLength: 64,
          enabled: !_busy,
          decoration: const InputDecoration(labelText: 'Section name'),
          onChanged: (v) => setState(() => _name = v),
        ),
        if (_error != null) _SectionError(_error!),
        const SizedBox(height: 16),
        MimiPrimaryButton(
          label: 'Save section',
          onPressed: _busy || _name.trim().isEmpty ? null : _save,
        ),
      ],
    ),
  );
}

class SavedSectionsPanel extends StatefulWidget {
  const SavedSectionsPanel({
    super.key,
    required this.load,
    required this.install,
  });
  final Future<List<Map<String, dynamic>>> Function() load;
  final Future<void> Function(
    Object id,
    Map<String, dynamic> settings,
    bool delivery,
  )
  install;

  @override
  State<SavedSectionsPanel> createState() => _SavedSectionsPanelState();
}

class _SavedSectionsPanelState extends State<SavedSectionsPanel> {
  late Future<List<Map<String, dynamic>>> _sections = widget.load();

  @override
  Widget build(BuildContext context) => EventPanelPage(
    title: 'Saved sections',
    child: FutureBuilder<List<Map<String, dynamic>>>(
      future: _sections,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Column(
            children: [
              _SectionError(_message(snapshot.error!)),
              MimiLink(
                label: 'Try again',
                onPressed: () => setState(() => _sections = widget.load()),
              ),
            ],
          );
        }
        if (!snapshot.hasData)
          return const Center(child: CircularProgressIndicator());
        final sections = snapshot.data!;
        if (sections.isEmpty) {
          return const Text(
            'Open More actions on a section and choose Save section. Your saved sections will appear here.',
          );
        }
        return EventPanelCard(
          children: [
            for (final section in sections)
              EventPanelRow(
                icon: Icons.bookmark_outline,
                title: '${section['name']}',
                onTap: () async {
                  final pop = EventPanel.popper(context);
                  final installed = await showEventPanel<bool>(
                    context: context,
                    builder: (_) => _InstallSectionPanel(
                      section: section,
                      install: widget.install,
                    ),
                  );
                  if (installed == true && context.mounted) pop();
                },
              ),
          ],
        );
      },
    ),
  );
}

class _InstallSectionPanel extends StatefulWidget {
  const _InstallSectionPanel({required this.section, required this.install});
  final Map<String, dynamic> section;
  final Future<void> Function(Object, Map<String, dynamic>, bool) install;

  @override
  State<_InstallSectionPanel> createState() => _InstallSectionPanelState();
}

class _InstallSectionPanelState extends State<_InstallSectionPanel> {
  final _form = GlobalKey<FormState>();
  final _settings = <String, dynamic>{};
  bool _delivery = false;
  bool _busy = false;
  String? _error;

  Future<void> _add() async {
    if (_busy || !_form.currentState!.validate()) return;
    _form.currentState!.save();
    setState(() {
      _busy = true;
      _error = null;
    });
    final pop = EventPanel.popper(context);
    try {
      await widget.install(
        widget.section['id'] as Object,
        _settings,
        _delivery,
      );
      if (mounted) pop(true);
    } catch (e) {
      if (mounted)
        setState(() {
          _busy = false;
          _error = _message(e);
        });
    }
  }

  Widget _field(Map field) {
    final key = field['key'] as String;
    final label = (field['label'] ?? key.replaceAll('_', ' ')).toString();
    final type = field['type'];
    final value = field['default'];
    if (type == 'boolean') {
      return EventPanelSwitchRow(
        title: label,
        value: (_settings[key] ?? value) == true,
        onChanged: (v) {
          if (!_busy) setState(() => _settings[key] = v);
        },
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        enabled: !_busy,
        initialValue: value?.toString() ?? '',
        keyboardType: type == 'number'
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : type == 'date'
            ? TextInputType.datetime
            : TextInputType.text,
        decoration: InputDecoration(
          labelText: label,
          hintText: type == 'date' ? 'YYYY-MM-DD' : null,
        ),
        validator: (v) {
          final text = v?.trim() ?? '';
          if (text.isEmpty && value == null) return null;
          if (type == 'number' && !(num.tryParse(text)?.isFinite ?? false))
            return 'Enter a number.';
          if (type == 'date') {
            final day = DateTime.tryParse(text);
            if (day == null || text != day.toIso8601String().split('T').first)
              return 'Enter a date as YYYY-MM-DD.';
          }
          return null;
        },
        onSaved: (v) {
          final text = v ?? '';
          if (text != (value?.toString() ?? '')) {
            _settings[key] = type == 'number' ? num.parse(text.trim()) : text;
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => EventPanelPage(
    title: '${widget.section['name']}',
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final field
              in (widget.section['settings'] as List? ?? const [])
                  .whereType<Map>())
            _field(field),
          if (widget.section['delivery'] == true)
            EventPanelSwitchRow(
              title: 'Enable reminders and automations',
              subtitle:
                  'Let this section send messages and run its timed or event-based actions here.',
              value: _delivery,
              onChanged: (v) {
                if (!_busy) setState(() => _delivery = v);
              },
            ),
          if (_error != null) _SectionError(_error!),
          const SizedBox(height: 12),
          MimiPrimaryButton(
            label: 'Add to event',
            onPressed: _busy ? null : _add,
          ),
        ],
      ),
    ),
  );
}

class _SectionError extends StatelessWidget {
  const _SectionError(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    ),
  );
}
