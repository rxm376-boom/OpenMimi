import 'package:flutter/material.dart';

import '../services/page_documents.dart';

class PublishPageButton extends StatefulWidget {
  const PublishPageButton({
    super.key,
    required this.token,
    required this.id,
    required this.revision,
    this.onPublished,
  });
  final String token;
  final int id, revision;
  final ValueChanged<int>? onPublished;

  @override
  State<PublishPageButton> createState() => _PublishPageButtonState();
}

class _PublishPageButtonState extends State<PublishPageButton> {
  bool _working = false;
  bool _published = false;

  Future<void> _publish() async {
    setState(() => _working = true);
    try {
      final review = await editPageDocument(widget.token, 'validate_draft', {
        'draft_id': widget.id,
      });
      if (!mounted) return;
      if (review['published'] == true) {
        _finish(review['event_id']);
        return;
      }
      if (review['revision'] != widget.revision)
        throw Exception(
          'The page changed. Open its current revision before publishing.',
        );
      if (review['valid'] != true)
        throw Exception('This draft needs changes before it can be published.');
      final impacts = (review['impacts'] as List).cast<Map>();
      final confirmed = <String>{};
      final yes = await showDialog<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text('Publish ${review['title']}?'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Version ${widget.revision} will become the event page.',
                  ),
                  for (final impact in impacts)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: confirmed.contains(impact['id']),
                      title: Text('Remove access to ${impact['source']}'),
                      subtitle: Text(
                        '${impact['records']} saved records · ${impact['surface']}'
                        '${impact['removed_fields'] is List && (impact['removed_fields'] as List).isNotEmpty ? ' · Fields: ${(impact['removed_fields'] as List).join(', ')}' : ''}',
                      ),
                      onChanged: (on) => update(() {
                        if (on == true) {
                          confirmed.add(impact['id'] as String);
                        } else {
                          confirmed.remove(impact['id']);
                        }
                      }),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: confirmed.length == impacts.length
                    ? () => Navigator.pop(dialog, true)
                    : null,
                child: const Text('Publish'),
              ),
            ],
          ),
        ),
      );
      if (yes != true || !mounted) return;
      final published = await editPageDocument(widget.token, 'publish_draft', {
        'draft_id': widget.id,
        'base_revision': widget.revision,
        'idempotency_key': 'publish-${widget.id}-${widget.revision}',
        'confirmed_impacts': confirmed.toList()..sort(),
      });
      if (!mounted) return;
      _finish(published['event_id']);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _finish(Object? eventId) {
    setState(() => _published = true);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Event published.')));
    if (eventId is int) widget.onPublished?.call(eventId);
  }

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: _working || _published ? null : _publish,
    child: Text(_published ? 'Published' : 'Publish changes'),
  );
}
