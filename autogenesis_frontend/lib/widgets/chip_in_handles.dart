// WHERE CHIP-INS GO (SETTINGS-PLAN §4; the desk's door Sep 30 2026).
//
// The owner's Venmo, Cash App and PayPal: where a guest's Chip in button
// sends the cost. They belong to the owner's ACCOUNT – saved to the profile,
// used by every event they host – so they are written at once, never staged.
//
// Two doors ask for them: Settings' Cost section, beside the chip-in switch,
// and the desk, when Ask Mimi's chip-in card finds none saved. One list of
// providers for both, so the two can never offer different ones.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import '../services/user_channel_service.dart';
import 'event_panel.dart';
import 'text_roles.dart';

/// (profile key, name, hint) – in the order the Chip in button lists them.
const kChipInHandleFields = <(String, String, String)>[
  ('venmo', 'Venmo', 'your-venmo'),
  ('cashapp', 'Cash App', 'yourcashtag'),
  ('paypal', 'PayPal', 'your-paypal-me'),
];

/// The desk's door: ask the owner where chip-ins go, filled in with any
/// handle their ask named, and save it to their profile. True once at least
/// one is saved; false when they put the panel away.
Future<bool> askChipInHandles(
  BuildContext context, {
  required UserChannelService userSvc,
  int? buildId,
  Map<String, String> prefill = const {},
  DesignTokens? tokens,
}) async {
  final saved = await showEventPanel<bool>(
    context: context,
    tokens: tokens,
    builder: (_) => _ChipInHandlesPanel(userSvc: userSvc, buildId: buildId, prefill: prefill),
  );
  return saved == true;
}

class _ChipInHandlesPanel extends StatefulWidget {
  const _ChipInHandlesPanel({required this.userSvc, required this.buildId, required this.prefill});

  final UserChannelService userSvc;
  final int? buildId;
  final Map<String, String> prefill;

  @override
  State<_ChipInHandlesPanel> createState() => _ChipInHandlesPanelState();
}

class _ChipInHandlesPanelState extends State<_ChipInHandlesPanel> {
  late final Map<String, TextEditingController> _handles = {
    for (final f in kChipInHandleFields)
      f.$1: TextEditingController(
        text: widget.prefill[f.$1] ?? '${widget.userSvc.myProfile?.payments[f.$1] ?? ''}',
      ),
  };
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _handles.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _any => _handles.values.any((c) => c.text.trim().isNotEmpty);

  Future<void> _save() async {
    // Captured before the await: a panel closes through its own scope.
    final close = EventPanel.popper(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    final typed = {for (final f in kChipInHandleFields) f.$1: _handles[f.$1]!.text.trim()};
    try {
      await widget.userSvc.updateProfile({
        // The whole map, as Profile settings sends it: a blank clears.
        'payments': {...?widget.userSvc.myProfile?.payments, ...typed},
      });
      for (final f in kChipInHandleFields) {
        if (typed[f.$1]!.isNotEmpty) {
          FunnelClient.instance.track('chip_in_handle_set', buildId: widget.buildId, props: {'provider': f.$1, 'door': 'desk'});
        }
      }
      if (mounted) close(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = "Couldn't save where chip-ins go – try again.";
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    return EventPanelPage(
      title: 'Where chip-ins go',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            "Once guests say Going, their Chip in button sends the cost here. It's saved to your profile, so every event you host uses it. Add at least one.",
            style: roleStyle(TextRole.body, tokens: t, color: t?.textMuted),
          ),
          const SizedBox(height: 16),
          for (final f in kChipInHandleFields) ...[
            TextField(
              key: ValueKey('desk-handle-${f.$1}'),
              controller: _handles[f.$1],
              enabled: !_saving,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: f.$2,
                hintText: f.$3,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (_error != null)
            Text(_error!, style: roleStyle(TextRole.caption, tokens: t, color: t?.toneColor('danger'))),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _saving || !_any ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save and turn on chip-in'),
          ),
        ],
      ),
    );
  }
}
