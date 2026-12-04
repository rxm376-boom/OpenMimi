// HIDDEN MEMORIES (owner, Sep 25 2026) – the past events this person took out
// of their own memories gallery, with a way back.
//
// Hiding happens in the gallery (hold a tile); bringing one back happens here.
// WHERE IT LIVES (owner, Sep 27 2026): with the memories, behind an icon-only
// button in Photos & files' top row – it was a card in profile settings. Still
// no "Hidden (n)" door on the wall itself (ruled out Sep 25): the wall is for
// the memories you keep, and the way to what you put away is one quiet icon.
//
// The rows are the gallery's own (`UserChannelService.hiddenMemories`), so a
// hide from the gallery shows up here at once, and a "Show" here puts the
// tile straight back on the wall.
//
// REMOVE FOR GOOD (owner, Sep 27 2026) lives HERE and only here – the gallery
// keeps its one reversible Hide. A memory removed for good leaves this list
// too, never comes back, and its event stops reaching this person; nobody
// else's memories change and nobody is told.

import 'package:flutter/material.dart';

import '../models/build.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import '../ui/memories_grid.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open the Hidden memories page – the house frame, the list, a way back.
Future<void> openHiddenMemories(BuildContext context, UserChannelService svc) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HouseScope(child: MimiScreen(
        title: 'Hidden memories',
        body: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 8, bottom: 24),
          child: HiddenMemoriesCard(svc: svc, showHeading: false),
        ),
      )),
    ),
  );
}

class HiddenMemoriesCard extends StatefulWidget {
  const HiddenMemoriesCard({super.key, required this.svc, this.showHeading = true});

  final UserChannelService svc;

  /// False on its own page, whose title already says it.
  final bool showHeading;

  @override
  State<HiddenMemoriesCard> createState() => _HiddenMemoriesCardState();
}

class _HiddenMemoriesCardState extends State<HiddenMemoriesCard> {
  int? _busy;

  Future<void> _removeForGood(Build b) async {
    final title = (b.title ?? '').trim();
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove for good?'),
        content: Text(
          "${title.isEmpty ? 'This memory' : title} won't come back to your memories, and the event stops "
          "sending you anything. Nobody else's memories change.",
        ),
        actions: [
          MimiLink(label: 'Keep it hidden', onPressed: () => Navigator.of(ctx).pop(false)),
          FilledButton(
            key: const ValueKey('hidden-memory-remove-confirm'),
            style: mimiDangerStyle(compact: true),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove for good'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = b.id);
    final err = await widget.svc.removeMemoryForGood(b.id);
    if (!mounted) return;
    setState(() => _busy = null);
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(err ?? 'Removed for good.')),
    );
  }

  Future<void> _show(Build b) async {
    setState(() => _busy = b.id);
    final err = await widget.svc.setMemoryHidden(b.id, false);
    if (!mounted) return;
    setState(() => _busy = null);
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(err ?? 'Back in your memories.')),
    );
  }

  Widget _row(Build b) {
    final title = (b.title ?? '').trim();
    final icon = (b.icon ?? '').trim();
    return Padding(
      key: ValueKey('hidden-memory-${b.id}'),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text(
              icon.isEmpty || icon.startsWith('hero-') ? '📸' : icon,
              style: const TextStyle(fontSize: MimiType.heading),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.isEmpty ? 'Untitled' : title,
                  style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: context.house.text),
                ),
                Text(
                  MemoriesGrid.tileDay(b),
                  style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                ),
              ],
            ),
          ),
          MimiLink(
            key: ValueKey('hidden-memory-show-${b.id}'),
            label: 'Show',
            icon: Icons.visibility_outlined,
            onPressed: _busy != null ? null : () => _show(b),
          ),
          const SizedBox(width: 4),
          // An icon: the row already carries a title, a day and Show.
          MimiCircleButton(
            key: ValueKey('hidden-memory-remove-${b.id}'),
            icon: Icons.delete_forever_outlined,
            tooltip: 'Remove for good',
            onCard: true,
            onPressed: _busy != null ? null : () => _removeForGood(b),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final hidden = widget.svc.hiddenMemories();
        return MimiCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.showHeading) ...[
                      const MimiHeading('Hidden memories'),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      hidden.isEmpty
                          ? 'Nothing hidden. Hold a memory in your gallery to hide it – only your own gallery changes.'
                          : "Taken out of your memories gallery. Nobody else's changed. Show one to put it back, "
                              'or remove it for good.',
                      style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                    ),
                  ],
                ),
              ),
              for (final b in hidden) ...[
                Divider(height: 1, thickness: 1, color: context.house.hairline),
                _row(b),
              ],
            ],
          ),
        );
      },
    );
  }
}
