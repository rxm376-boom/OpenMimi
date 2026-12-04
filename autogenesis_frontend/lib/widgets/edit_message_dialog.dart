import 'package:flutter/material.dart';
import 'mimi_ui.dart';

/// EDIT (Sep 2026) – the one editor for correcting something you sent: a chat
/// message, a direct message, or a message a host sent out. Returns the new
/// words, or null when the person cancelled or changed nothing. Emptying it is
/// refused here (that is a delete, which has its own confirm).
///
/// [note] says what an edit does and does not do where the person decides –
/// above all that nothing is sent again.
Future<String?> showEditMessageDialog(
  BuildContext context, {
  required String initial,
  String title = 'Edit message',
  String? note,
  int maxLength = 2000,
  Color? background,
  String saveLabel = 'Save',
}) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => _EditMessageDialog(
      initial: initial,
      title: title,
      note: note,
      maxLength: maxLength,
      background: background,
      saveLabel: saveLabel,
    ),
  );
}

class _EditMessageDialog extends StatefulWidget {
  const _EditMessageDialog({
    required this.initial,
    required this.title,
    required this.note,
    required this.maxLength,
    required this.background,
    required this.saveLabel,
  });

  final String initial;
  final String title;
  final String? note;
  final int maxLength;
  final Color? background;

  /// The confirming button's words ("Post and save" when answering).
  final String saveLabel;

  @override
  State<_EditMessageDialog> createState() => _EditMessageDialogState();
}

class _EditMessageDialogState extends State<_EditMessageDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _canSave {
    final v = _ctrl.text.trim();
    return v.isNotEmpty && v != widget.initial.trim();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: widget.background,
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _ctrl,
              autofocus: true,
              minLines: 1,
              maxLines: 6,
              maxLength: widget.maxLength,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) => setState(() {}),
            ),
            if (widget.note != null) ...[
              const SizedBox(height: 4),
              Text(
                widget.note!,
                style: const TextStyle(fontSize: MimiType.rowLine, height: 1.35),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _canSave
              ? () => Navigator.of(context).pop(_ctrl.text.trim())
              : null,
          child: Text(widget.saveLabel),
        ),
      ],
    );
  }
}
