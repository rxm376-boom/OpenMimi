// lib/widgets/review_sheet.dart
//
// UX-AUDIT-6 M2 — THE REVIEW SCREEN: everything waiting on a host's look.
//
// Reported chat messages, photos / guestbook entries / reviews somebody asked
// to take down, and what Mimi flagged on "Ask me" – one row each, with the
// answers the desk used to show one row at a time. It opens from the desk's
// single "N things to look at" row and from the desk's own Review button,
// which stays even when the row has been put down ("Not now"), so a host
// never has to wait for another report to get back here (owner, Sep 19 2026).
//
// The rows are the server's (`EventBrief.review_rows/1`): the same words and
// answers the desk has always used, so the two cannot describe one thing
// differently. Each answer goes where it always went – `resolve_report`,
// `screen_decide`, or `resolve_item_report` for the new kinds.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

Future<void> showReviewSheet(BuildContext context, BuildChannelService svc, {DesignTokens? tokens}) {
  return showEventPanel<void>(
    context: context,
    tokens: tokens,
    builder: (_) => _ReviewPage(svc: svc),
  );
}

class _ReviewPage extends StatefulWidget {
  const _ReviewPage({required this.svc});
  final BuildChannelService svc;

  @override
  State<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_ReviewPage> {
  List<Map<String, dynamic>>? _rows;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await widget.svc.reviewQueue();
    if (!mounted) return;
    setState(() => _rows = rows ?? const []);
  }

  Future<void> _answer(Map<String, dynamic> row, String value) async {
    final id = '${row['id']}';
    final action = row['action'] is Map ? Map<String, dynamic>.from(row['action']) : const <String, dynamic>{};
    setState(() => _busy.add(id));

    String? err;
    switch (action['kind']) {
      case 'report':
        final mid = action['message_id'];
        err = mid is int ? await widget.svc.resolveReport(mid, value) : 'Could not save that.';
      case 'screen':
        final sid = action['screening_id'];
        err = sid is int ? await widget.svc.screenDecide(sid, value) : 'Could not save that.';
      case 'item_report':
        err = await widget.svc.resolveItemReport('${action['target']}', value);
      default:
        err = 'Could not save that.';
    }

    if (!mounted) return;
    setState(() => _busy.remove(id));
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    setState(() => _rows = [...?_rows]..removeWhere((r) => '${r['id']}' == id));
    widget.svc.reviewCount.value = _rows?.length ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    final rows = _rows;

    return EventPanelPage(
      title: 'Reported and flagged',
      child: rows == null
          ? const Padding(padding: EdgeInsets.only(top: 24), child: Center(child: CircularProgressIndicator()))
          : rows.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    "Nothing to look at. When a guest reports something, or Mimi flags something a guest added, it waits here for you.",
                    style: TextStyle(fontSize: MimiType.body, height: 1.4, color: t.textMuted),
                  ),
                )
              : EventPanelCard(
                  indent: 14,
                  children: [for (final r in rows) _row(t, r)],
                ),
    );
  }

  Widget _row(DesignTokens t, Map<String, dynamic> r) {
    final action = r['action'] is Map ? Map<String, dynamic>.from(r['action']) : const <String, dynamic>{};
    final options = action['options'] is List
        ? (action['options'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    final image = '${action['image'] ?? ''}';
    final busy = _busy.contains('${r['id']}');

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${r['title'] ?? ''}', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: t.text)),
          if ('${r['detail'] ?? ''}'.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text('${r['detail']}', style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t.textMuted)),
          ],
          // The picture, so the host can look before deciding – they are the
          // one person who may. Small, and it fails quietly.
          if (image.isNotEmpty) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(image, height: 120, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final o in options)
                FilledButton(
                  style: eventPanelPillStyle(t, compact: true, house: context.house),
                  onPressed: busy ? null : () => _answer(r, '${o['value'] ?? ''}'),
                  child: Text('${o['label'] ?? ''}'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
