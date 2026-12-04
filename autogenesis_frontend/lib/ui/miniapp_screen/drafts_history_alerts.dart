part of '../miniapp_screen.dart';

// Draft banner, change bubbles, history sheet and the evolve snack.
// Split out of miniapp_screen.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in miniapp_screen.dart.

// _BarAction (the labelled tool button) was removed with the tool row it
// belonged to. Its four users — Add, Screenshot, Theme, Sources — became the
// mode switch and the overflow menu; the comment it carried about the row
// overflowing on phones is the reason both exist. Recover it from git if a
// future control genuinely needs a labelled peer in the bar.
// ======================================================================
// "WHAT CHANGED" BUBBLES
// ----------------------------------------------------------------------
// After an edit lands, a complete, plain-language signal of what changed floats
// at the top of the app: GREEN pills for things added, RED pills for things
// removed. Only the colors that apply are shown (add-only -> green only). This
// is the promise that a user never has to wonder what changed or discover
// something missing later. Tap anywhere to dismiss (also auto-dismisses).
// ======================================================================
// Floating "unpublished changes" bar shown to the owner when a draft from an
// earlier edit session is still staged. Resume / Publish / Discard.
//
// UNUSED SINCE AI-DOOR-PLAN (owner, Sep 22 2026): a request for input belongs
// on the desk, not floating over the page, so the desk's "Your edits aren't
// live yet · Look" row replaced it. Kept, not deleted (house rule), in case a
// passive on-page marker is ever wanted – that would start from here.
// ignore: unused_element
class _DraftBanner extends StatelessWidget {
  final DesignTokens tokens;
  final DateTime? touchedAt;
  final VoidCallback onResume;
  final VoidCallback onPublish;
  final VoidCallback onDiscard;

  const _DraftBanner({
    required this.tokens,
    // ignore: unused_element_parameter
    this.touchedAt,
    required this.onResume,
    required this.onPublish,
    required this.onDiscard,
  });

  // "just now" / "5m ago" / "3h ago" / "2d ago" — how stale the draft is
  // reads very differently at 2 minutes than at 2 days.
  String? get _age {
    final t = touchedAt;
    if (t == null) return null;
    final d = DateTime.now().difference(t);
    if (d.isNegative || d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final age = _age;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(14),
          color: tokens.surface,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 6,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Icon(Icons.edit_note, size: 20, color: tokens.accent),
                    Text(
                      'Unsaved changes',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: tokens.text,
                      ),
                    ),
                    if (age != null)
                      Text(
                        age,
                        style: TextStyle(
                          fontSize: MimiType.rowLine,
                          color: tokens.textMuted,
                        ),
                      ),
                  ],
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      onPressed: onDiscard,
                      child: const Text('Discard'),
                    ),
                    TextButton(
                      onPressed: onResume,
                      child: const Text('Resume'),
                    ),
                    FilledButton(
                      onPressed: onPublish,
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Retired (owner, Sep 30 2026): the Ask box's reply carries the builder's
// note instead. Kept, unreached, per the house rule on hidden-but-plumbed code.
// ignore: unused_element
class _ChangeBubbles extends StatelessWidget {
  final Map<String, dynamic> changes;
  final DesignTokens tokens;
  final VoidCallback onDismiss;

  const _ChangeBubbles({
    required this.changes,
    required this.tokens,
    required this.onDismiss,
  });

  static const _green = kMimiGood;
  static const _amber = kMimiHeadsUp;
  static const _red = kMimiDanger;

  List<String> _list(String key) {
    final v = changes[key];
    if (v is List) {
      return v
          .map((e) => e.toString())
          .where((e) => e.trim().isNotEmpty)
          .toList();
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final added = _list('added');
    final changed = _list('changed');
    final removed = _list('removed');
    if (added.isEmpty && changed.isEmpty && removed.isEmpty) {
      return const SizedBox.shrink();
    }

    final pills = <Widget>[
      for (final a in added) _pill(a, _green, Icons.add_rounded, tokens),
      for (final c in changed) _pill(c, _amber, Icons.swap_horiz_rounded, tokens),
      for (final r in removed) _pill(r, _red, Icons.remove_rounded, tokens),
    ];

    return SafeArea(
      bottom: false,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onDismiss,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          builder: (context, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, (1 - t) * -8),
              child: child,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'what changed · tap to dismiss',
                    style: TextStyle(fontSize: MimiType.micro, color: tokens.textFaint),
                  ),
                ),
                const SizedBox(height: 4),
                ...pills,
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Widget _pill(String text, Color color, IconData icon, DesignTokens tokens) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      constraints: const BoxConstraints(maxWidth: 460),
      decoration: BoxDecoration(
        // SOLID, the same tint laid over the page's surface. The bubbles sit
        // at the very top, over the event's floating toolbar – a see-through
        // pill let the icons show through its words (WALK-LOG journey 7).
        color: Color.alphaBlend(color.withValues(alpha: 0.12), tokens.surface),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: MimiType.body,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ======================================================================
// EDIT HISTORY SHEET
// ----------------------------------------------------------------------
// A readable timeline of every version: what the user asked for, when, and the
// plain-language change summary (green/amber/red mini-pills). "Go here" jumps
// back to any version — the change bubbles now double as a browsable history.
// ======================================================================
class _HistorySheet extends StatelessWidget {
  final BuildChannelService svc;
  final void Function(int index) onJump;

  const _HistorySheet({required this.svc, required this.onJump});

  static const _green = kMimiGood;
  static const _amber = kMimiHeadsUp;
  static const _red = kMimiDanger;

  // Delegates: the alerts pane on the desktop event page needs the same
  // spelling of "how long ago", and it lives on a different class. One
  // implementation rather than two clocks that will eventually disagree
  // about what an hour reads like.
  String _relTime(dynamic iso) => relativeTime(iso);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final versions = svc.versions;
        final latest = svc.latestIndex;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                  child: Row(
                    children: [
                      Text(
                        'Edit history',
                        style: roleStyle(TextRole.section, house: context.house),
                      ),
                      const Spacer(),
                      // VERSION time travel (published versions) — moved here
                      // from the edit bar, whose undo/redo now steps the
                      // in-progress draft session instead.
                      IconButton(
                        tooltip: 'Back one version',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.undo, size: 20),
                        onPressed: svc.canUndo ? svc.undo : null,
                      ),
                      IconButton(
                        tooltip: 'Forward one version',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.redo, size: 20),
                        onPressed: svc.canRedo ? svc.redo : null,
                      ),
                    ],
                  ),
                ),
                if (versions.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'No history yet. Make a change and it will show up here.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: versions.length,
                      itemBuilder: (context, i) {
                        final index = versions.length - 1 - i; // newest first
                        final v = versions[index];
                        final map = v is Map ? v : const {};
                        return _tile(map, index, index == latest);
                      },
                    ),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _tile(Map v, int index, bool isCurrent) {
    final prompt = (v['prompt'] ?? '').toString();
    final pills = <Widget>[];
    final changes = v['changes'];
    // THE NOTE (owner, Sep 30 2026): a version that carries the builder's own
    // lines reads as those; older versions keep their change pills.
    final noteRaw = changes is Map ? changes['note'] : null;
    final note = noteRaw is List ? [for (final l in noteRaw) l.toString()] : const <String>[];
    if (changes is Map && note.isEmpty) {
      void add(String key, Color color) {
        final list = changes[key];
        if (list is List) {
          for (final e in list) {
            pills.add(_miniPill(e.toString(), color));
          }
        }
      }

      add('added', _green);
      add('changed', _amber);
      add('removed', _red);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Colors.grey.withValues(alpha: 0.15)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      isCurrent
                          ? 'Current'
                          : 'Version ${v['version_number'] ?? index + 1}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: MimiType.body,
                        color: isCurrent ? _green : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _relTime(v['inserted_at']),
                      style: const TextStyle(fontSize: MimiType.micro, color: Colors.grey),
                    ),
                  ],
                ),
                if (prompt.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(prompt, style: const TextStyle(fontSize: MimiType.body)),
                ],
                for (final l in note) ...[
                  const SizedBox(height: 4),
                  Text(l, style: const TextStyle(fontSize: MimiType.body)),
                ],
                if (pills.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: pills),
                ],
              ],
            ),
          ),
          if (!isCurrent)
            TextButton(
              onPressed: () => onJump(index),
              child: const Text('Go here'),
            ),
        ],
      ),
    );
  }

  Widget _miniPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: MimiType.micro,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Snackbar content shown while an app/page evolves. Owns a 1s ticker so the
/// elapsed time counts up (the SnackBar itself isn't rebuilt), matching the
/// build-grid timer. `start` comes from userChannelSvc.evolvingBuilds[buildId].
class _EvolveSnackContent extends StatefulWidget {
  const _EvolveSnackContent({required this.start, required this.message});

  final DateTime? start;
  final String message;

  @override
  State<_EvolveSnackContent> createState() => _EvolveSnackContentState();
}

class _EvolveSnackContentState extends State<_EvolveSnackContent> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String get _elapsed {
    final start = widget.start;
    if (start == null) return '';
    final d = DateTime.now().difference(start);
    final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return ' ${d.inMinutes}:$secs';
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Styled for Mimi's cloud (light surface — see snackbar_ext).
        const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: MimiBrand.skyBlue,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text('${widget.message}...$_elapsed')),
      ],
    );
  }
}
