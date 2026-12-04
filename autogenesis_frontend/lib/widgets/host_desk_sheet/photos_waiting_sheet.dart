part of '../host_desk_sheet.dart';

// The photos-waiting sheet: the desk's "N photos waiting for you" row, opened.
// Same library as the desk: private names are shared, imports live in
// host_desk_sheet.dart.

// ── Photos waiting: the host looks first (photo approval on) ─────────────────

/// The desk row → every photograph still waiting, each with Show everyone /
/// Keep hidden. The host decides every one; nothing here is Mimi's call. Live
/// against the service's pending list, which every decision refreshes.
Future<void> showPhotosWaitingSheet(BuildContext context, BuildChannelService svc) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => _PhotosWaitingSheet(svc: svc),
  );
}

class _PhotosWaitingSheet extends StatefulWidget {
  const _PhotosWaitingSheet({required this.svc});
  final BuildChannelService svc;

  @override
  State<_PhotosWaitingSheet> createState() => _PhotosWaitingSheetState();
}

class _PhotosWaitingSheetState extends State<_PhotosWaitingSheet> {
  final Set<String> _busy = {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    widget.svc.addListener(_onSvc);
    widget.svc.listPendingMemories().whenComplete(() {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    widget.svc.removeListener(_onSvc);
    super.dispose();
  }

  void _onSvc() {
    if (mounted) setState(() {});
  }

  Future<void> _decide(String ref, bool show) async {
    setState(() => _busy.add(ref));
    if (show) {
      await widget.svc.approveMemory(ref);
    } else {
      await widget.svc.hideMemory(ref);
    }
    if (mounted) setState(() => _busy.remove(ref));
  }

  @override
  Widget build(BuildContext context) {
    final t = _panelTokens(context);
    final muted = t.textMuted;
    final waiting = widget.svc.pendingMemories;
    return EventPanelPage(
      title: waiting.isEmpty
          ? 'No photos waiting'
          : (waiting.length == 1 ? '1 photo waiting' : '${waiting.length} photos waiting'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Show everyone puts it on the album for the whole event. Keep hidden leaves it with whoever added it – nothing is deleted.',
            style: TextStyle(fontSize: MimiType.rowLine, color: muted),
          ),
          const SizedBox(height: 12),
          if (!_loaded && waiting.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (waiting.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text('Every photo has an answer.', style: TextStyle(fontSize: MimiType.body, color: muted)),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: waiting.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (_, i) {
                  final m = waiting[i];
                  final ref = '${m['id'] ?? ''}';
                  final url = '${m['url'] ?? ''}';
                  final video = m['kind'] == 'video';
                  final caption = '${m['caption'] ?? ''}';
                  final busy = _busy.contains(ref);
                  return EventPanelCard(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: AspectRatio(
                          aspectRatio: 4 / 3,
                          child: video || url.isEmpty
                              ? Container(
                                  color: t.surfaceInset,
                                  alignment: Alignment.center,
                                  child: Icon(video ? Icons.play_circle_outline : Icons.image_outlined, size: 40, color: muted),
                                )
                              : Image.network(
                                  url,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Container(
                                    color: t.surfaceInset,
                                    alignment: Alignment.center,
                                    child: Icon(Icons.broken_image_outlined, color: muted),
                                  ),
                                ),
                        ),
                      ),
                      if (caption.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                          child: Text(caption, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: MimiType.body, color: t.textStrong)),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            TextButton(
                              style: TextButton.styleFrom(foregroundColor: eventPanelInk(t, house: context.house), shape: const StadiumBorder()),
                              onPressed: busy || ref.isEmpty ? null : () => _decide(ref, false),
                              child: const Text('Keep hidden'),
                            ),
                            FilledButton(
                              style: _panelPrimaryStyle(t, height: 36).copyWith(
                                textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800)),
                              ),
                              onPressed: busy || ref.isEmpty ? null : () => _decide(ref, true),
                              child: const Text('Show everyone'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
