import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/image_shrink.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';

/// One-button attachment picker shared by the create and evolve dialogs.
///
/// The user picks any supported file; the KIND is inferred from the
/// extension (image / csv / pdf), uploaded via a presigned URL, and the
/// resulting descriptor {kind, url, name} is reported through [onChanged].
/// Only descriptors travel with the prompt — never bytes.
class PromptAttachmentPicker extends StatefulWidget {
  final UserChannelService svc;
  final ValueChanged<List<Map<String, dynamic>>> onChanged;
  final bool enabled;

  /// COMPACT mode (events-pivot create sheet): the widget renders ONLY the
  /// attached-file chips (nothing at all while empty), and the pick action is
  /// triggered externally — a paperclip IconButton in the prompt field's
  /// suffix calls [PromptAttachmentPickerState.pick] through a GlobalKey.
  /// Default (false) keeps the original button + helper caption for the
  /// evolve dialog's existing layout.
  final bool compact;

  /// Fired when an upload starts/finishes — lets a compact host swap its
  /// paperclip for a spinner without owning the upload.
  final ValueChanged<bool>? onUploadingChanged;

  const PromptAttachmentPicker({
    super.key,
    required this.svc,
    required this.onChanged,
    this.enabled = true,
    this.compact = false,
    this.onUploadingChanged,
  });

  @override
  State<PromptAttachmentPicker> createState() => PromptAttachmentPickerState();
}

class PromptAttachmentPickerState extends State<PromptAttachmentPicker> {
  static const _exts = ['png', 'jpg', 'jpeg', 'webp', 'gif', 'csv', 'tsv', 'txt', 'pdf'];

  static const _mimeByExt = {
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'csv': 'text/csv',
    'tsv': 'text/csv',
    'txt': 'text/csv',
    'pdf': 'application/pdf',
  };

  final List<Map<String, dynamic>> _attachments = [];
  bool _uploading = false;

  String _kindForExt(String ext) {
    if (['png', 'jpg', 'jpeg', 'webp', 'gif'].contains(ext)) return 'image';
    if (ext == 'pdf') return 'pdf';
    return 'csv';
  }

  int _capForKind(String kind) => switch (kind) {
        'image' => 4500000,
        'pdf' => 8000000,
        _ => 2000000,
      };

  /// Whether an upload is in flight — lets an external trigger (the compact
  /// mode's paperclip) show its own progress state.
  bool get uploading => _uploading;

  /// External trigger for compact mode; also the internal button's action.
  Future<void> pick() => _pick();

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: _exts,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.bytes == null) return;

    final ext = (file.extension ?? '').toLowerCase();
    final kind = _kindForExt(ext);
    final contentType = _mimeByExt[ext] ?? 'application/octet-stream';

    // Shrunk BEFORE the cap: a photo too big as taken is usually fine once
    // shrunk, and refusing it would be refusing a picture the upload could
    // carry (services/image_shrink.dart).
    final bytes = kind == 'image'
        ? await shrinkImageForUpload(file.bytes!, contentType)
        : file.bytes!;

    final cap = _capForKind(kind);
    if (bytes.length > cap) {
      _toast('File too large (max ${cap ~/ 1000000}MB)', error: true);
      return;
    }

    setState(() => _uploading = true);
    widget.onUploadingChanged?.call(true);
    try {
      final urls =
          await widget.svc.requestPromptUploadUrl(file.name, contentType, kind, size: bytes.length);
      await UserChannelService.uploadBytesToUrl(
          urls['upload_url']!, bytes, contentType);

      setState(() {
        _attachments.add({'kind': kind, 'url': urls['file_url'], 'name': file.name});
      });
      widget.onChanged(List.of(_attachments));
    } catch (e) {
      _toast(e.toString().replaceAll('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _uploading = false);
      widget.onUploadingChanged?.call(false);
    }
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(msg), backgroundColor: error ? Colors.red : null),
    );
  }

  IconData _iconFor(String kind) => switch (kind) {
        'image' => Icons.image,
        'pdf' => Icons.picture_as_pdf,
        _ => Icons.table_chart,
      };

  @override
  Widget build(BuildContext context) {
    // Compact: chips only, zero height while empty. The trigger and its
    // spinner live in the host's field suffix (see create_app_dialog).
    if (widget.compact) {
      if (_attachments.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var i = 0; i < _attachments.length; i++)
              Chip(
                avatar: Icon(
                  _iconFor(_attachments[i]['kind'].toString()),
                  size: 16,
                ),
                label: Text(
                  _attachments[i]['name'].toString(),
                  style: const TextStyle(fontSize: MimiType.caption),
                  overflow: TextOverflow.ellipsis,
                ),
                onDeleted: !widget.enabled
                    ? null
                    : () {
                        setState(() => _attachments.removeAt(i));
                        widget.onChanged(List.of(_attachments));
                      },
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: (!widget.enabled || _uploading) ? null : _pick,
              icon: const Icon(Icons.attach_file, size: 18),
              label: const Text('Attach a file'),
            ),
            if (_uploading)
              const SizedBox(
                  width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            for (var i = 0; i < _attachments.length; i++)
              Chip(
                avatar: Icon(_iconFor(_attachments[i]['kind'].toString()), size: 16),
                label: Text(
                  _attachments[i]['name'].toString(),
                  style: const TextStyle(fontSize: MimiType.caption),
                  overflow: TextOverflow.ellipsis,
                ),
                onDeleted: !widget.enabled
                    ? null
                    : () {
                        setState(() => _attachments.removeAt(i));
                        widget.onChanged(List.of(_attachments));
                      },
              ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.only(left: 8, top: 2),
          child: Text(
            'Screenshot → design inspiration · CSV → your event gets built around the data · PDF → content for the event',
            style: TextStyle(fontSize: MimiType.micro, color: Colors.grey),
          ),
        ),
      ],
    );
  }
}
