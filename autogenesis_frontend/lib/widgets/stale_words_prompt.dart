// WALK (Sep 23 2026) — THE EVENT'S WORDS AFTER ITS DATE, TIME OR PLACE MOVED.
//
// Taco Night moved to Wednesday and its pitch still said "Saturday October
// 10", right above the new date. The server finds the lines that still name
// the old details and rewrites each in the same shape (`StaleWords`); this is
// where the host sees them, before and after, and decides. Nothing changes
// until they tap, and the server writes the rewrite it computed – never the
// text shown here – so what guests read is what the host approved.
//
// Two doors ask the same question: the save that moved the fact (the reply's
// `words`, via [BuildChannelService.pendingWords]) and the desk row that waits
// if the host closed that without deciding.

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';

/// Ask about the lines the last save left naming the old details. [lines]
/// overrides the pending ones (the desk row carries its own).
Future<void> askToUpdateWords(
  BuildContext context,
  BuildChannelService svc, {
  List<Map<String, dynamic>>? lines,
}) async {
  final pending = lines ?? svc.pendingWords;
  svc.clearPendingWords();
  if (pending == null || pending.isEmpty || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  final answer = await showDialog<Set<String>>(
    context: context,
    builder: (_) => _WordsDialog(lines: pending),
  );
  if (answer == null) return; // closed: the desk keeps the question

  final err = answer.isEmpty ? await svc.keepWords() : await svc.updateWords(answer.toList());
  messenger.showSnackBarCapped(
    SnackBar(
      content: Text(err ?? (answer.isEmpty ? 'Left as they are.' : 'Updated – guests read the new details.')),
      backgroundColor: err == null ? null : Colors.red,
    ),
  );
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog({required this.lines});

  final List<Map<String, dynamic>> lines;

  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  late final Set<String> _keep = {for (final l in widget.lines) '${l['key']}'};

  @override
  Widget build(BuildContext context) {
    final many = widget.lines.length > 1;
    return AlertDialog(
      title: const Text("Update your event's words?"),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                many
                    ? 'These still name the old details. Guests read them beside the new ones.'
                    : 'This still names the old details. Guests read it beside the new ones.',
                style: const TextStyle(fontSize: MimiType.rowLine, color: Colors.black87),
              ),
              const SizedBox(height: 12),
              for (final l in widget.lines) _line(l, many),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(<String>{}),
          child: const Text('Leave them'),
        ),
        FilledButton(
          onPressed: _keep.isEmpty ? null : () => Navigator.of(context).pop(Set<String>.from(_keep)),
          child: const Text('Update'),
        ),
      ],
    );
  }

  Widget _line(Map<String, dynamic> l, bool many) {
    final key = '${l['key']}';
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${l['was'] ?? ''}',
          style: const TextStyle(
            fontSize: MimiType.caption,
            color: Colors.black45,
            decoration: TextDecoration.lineThrough,
          ),
        ),
        const SizedBox(height: 4),
        Text('${l['now'] ?? ''}', style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: many
          ? CheckboxListTile(
              value: _keep.contains(key),
              onChanged: (v) => setState(() => v == true ? _keep.add(key) : _keep.remove(key)),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: body,
            )
          : body,
    );
  }
}
