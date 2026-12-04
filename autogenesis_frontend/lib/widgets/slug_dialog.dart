import '../config.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';

/// Owner-only: claim, change or remove the event's CUSTOM ADDRESS
/// (`<slug>.mimi.example`) – ADDRESS-PLAN: an option on any rung, never a
/// rung of its own. Lowercase letters/numbers/hyphens; the server enforces
/// uniqueness, format, and a reserved-name list, returning a friendly error.
class SlugDialog extends StatefulWidget {
  final BuildChannelService svc;
  const SlugDialog({super.key, required this.svc});

  @override
  State<SlugDialog> createState() => _SlugDialogState();
}

class _SlugDialogState extends State<SlugDialog> {
  final _slug = TextEditingController();
  bool _saving = false;
  String? _error;
  String? _savedUrl;
  late final bool _isEdit;

  @override
  void initState() {
    super.initState();
    final current = widget.svc.slug;
    _isEdit = current != null;
    if (current != null) _slug.text = current;
  }

  @override
  void dispose() {
    _slug.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final slug = _slug.text.trim().toLowerCase();
    if (slug.isEmpty) {
      setState(() => _error = 'Enter a name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final res = await widget.svc.setSlug(slug);
    if (!mounted) return;
    if (res['ok'] == true) {
      setState(() {
        _saving = false;
        _savedUrl = res['url']?.toString();
      });
    } else {
      setState(() {
        _saving = false;
        _error = res['message']?.toString() ?? 'That address is unavailable.';
      });
    }
  }

  // Back to the event's usual address, which never stopped working.
  Future<void> _remove() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final res = await widget.svc.setSlug('');
    if (!mounted) return;
    if (res['ok'] == true) {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text('Custom address removed')),
      );
    } else {
      setState(() {
        _saving = false;
        _error = res['message']?.toString() ?? 'Something went wrong.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (_savedUrl != null) {
      return AlertDialog(
        title: const Text('Custom address set'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Share now sends this address:'),
            const SizedBox(height: 8),
            SelectableText(_savedUrl!,
                style: TextStyle(fontWeight: FontWeight.w600, color: scheme.primary)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: _savedUrl!));
              ScaffoldMessenger.of(context).showSnackBarCapped(
                const SnackBar(content: Text('Address copied')),
              );
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    }

    return AlertDialog(
      title: Text(_isEdit ? 'Change the custom address' : 'Custom address'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _isEdit
                  ? "The old custom address stops working. The event's usual "
                      'link keeps working.'
                  : "An address that's easy to say out loud. Share sends it, "
                      "and the event's usual link keeps working.",
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _slug,
                    autofocus: true,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9-]')),
                    ],
                    decoration: const InputDecoration(
                      hintText: 'oakwood-hoa',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                Text('.${Config.webApexDomain}',
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: scheme.error, fontSize: MimiType.body)),
            ],
          ],
        ),
      ),
      actions: [
        if (_isEdit)
          TextButton(
            onPressed: _saving ? null : _remove,
            child: const Text('Remove'),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(_isEdit ? 'Update' : 'Claim'),
        ),
      ],
    );
  }
}
