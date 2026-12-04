// lib/ui/require_username_dialog.dart
//
// Shown when a user attempts a username-gated action (publish, friend
// request) and they have no username set. The dialog:
//
//   1. Shows a username text field with inline availability check.
//   2. On Save: sets the username via channel.
//   3. On success: closes itself and runs the original action callback so
//      the user gets what they wanted without manually retrying.
//
// Pattern at call site:
//
//   try {
//     await svc.setVisibility(buildId, "public");
//   } on NeedsUsernameException catch (_) {
//     final ok = await showRequireUsernameDialog(
//       context: context,
//       userChannelSvc: svc,
//       onUsernameSet: () => svc.setVisibility(buildId, "public"),
//     );
//     // ok==true means username was set AND original action succeeded.
//   }

import 'dart:async';
import 'package:flutter/material.dart';

import '../services/user_channel_service.dart';
import '../widgets/mimi_ui.dart';

/// Returns true if username was set AND the retry succeeded. False if the
/// user cancelled or the action failed even after the username was set.
Future<bool> showRequireUsernameDialog({
  required BuildContext context,
  required UserChannelService userChannelSvc,
  required Future<void> Function() onUsernameSet,
  String purpose = 'continue',
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _RequireUsernameDialog(
      userChannelSvc: userChannelSvc,
      onUsernameSet: onUsernameSet,
      purpose: purpose,
    ),
  );
  return result == true;
}

class _RequireUsernameDialog extends StatefulWidget {
  final UserChannelService userChannelSvc;
  final Future<void> Function() onUsernameSet;
  final String purpose;

  const _RequireUsernameDialog({
    required this.userChannelSvc,
    required this.onUsernameSet,
    required this.purpose,
  });

  @override
  State<_RequireUsernameDialog> createState() => _RequireUsernameDialogState();
}

class _RequireUsernameDialogState extends State<_RequireUsernameDialog> {
  final _ctrl = TextEditingController();
  Timer? _debounce;
  bool? _available;
  bool _checking = false;
  bool _saving = false;
  String? _errorText;

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    setState(() {
      _available = null;
      _errorText = null;
      _checking = value.trim().length >= 3;
    });

    if (value.trim().length < 3) {
      setState(() => _checking = false);
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 400), () async {
      final ok =
          await widget.userChannelSvc.checkUsernameAvailable(value.trim());
      if (!mounted) return;
      setState(() {
        _available = ok;
        _checking = false;
      });
    });
  }

  Future<void> _submit() async {
    if (_available != true) return;

    setState(() {
      _saving = true;
      _errorText = null;
    });

    try {
      await widget.userChannelSvc.setUsername(_ctrl.text.trim());
      // Username set. Now retry the original action.
      await widget.onUsernameSet();
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = e.toString().replaceAll('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.alternate_email),
          SizedBox(width: 8),
          Text('Set a username'),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'You need a username to ${widget.purpose}. Pick one. You can change it later in Settings.',
            style: const TextStyle(fontSize: MimiType.body),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _ctrl,
            autofocus: true,
            onChanged: _onChanged,
            enabled: !_saving,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'e.g. alice42',
              prefixText: '@',
              errorText: _errorText,
              suffixIcon: _checking
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : _available == true
                      ? const Icon(Icons.check_circle, color: Colors.green)
                      : _available == false
                          ? const Icon(Icons.error, color: kHouseDangerFill)
                          : null,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '3-30 characters, letters/numbers/underscore only.',
            style: TextStyle(fontSize: MimiType.micro, color: context.house.muted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: (_available == true && !_saving) ? _submit : null,
          child: _saving
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Text('Save & continue'),
        ),
      ],
    );
  }
}