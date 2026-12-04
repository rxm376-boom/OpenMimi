part of '../ast_renderer.dart';

// Edit-mode helpers and pickers: add button, scroll reveal, mood, currently, stickers.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

/// EDIT-MODE "ADD BLOCK" — the dashed append affordance at the end of a
/// Page/Band/Section flow. Pure edit chrome (mounted only in Edit Mode,
/// never part of the AST); tapping hands an 'add_into' request to the host,
/// which opens the add palette.
class _AddBlockButton extends StatelessWidget {
  final VoidCallback onTap;
  /// Where it adds, when "Add block" alone would not say – a platform part's
  /// slot (COMPONENT-CONTRACT-PLAN §4).
  final String label;

  const _AddBlockButton({required this.onTap, this.label = 'Add block'});

  @override
  Widget build(BuildContext context) {
    final tok = TokenScope.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: CustomPaint(
          painter: _DashedBorderPainter(color: tok.accent.withOpacity(0.55)),
          child: SizedBox(
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_rounded, size: 16, color: tok.accentInk),
                  const SizedBox(width: 6),
                  // A slot's label ("Add above the question") is longer than
                  // "Add block" and wraps at the largest text sizes.
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: tok.accentInk,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// SCROLL-REVEAL: fades a section up the first time it enters the viewport
/// (play-once per mount). Listens to the enclosing Scrollable's position
/// directly — no extra packages — and reveals at ~92% of viewport height so
/// sections greet the scroll instead of already sitting there. Above-the-fold
/// sections reveal on the first post-frame check, so initial load animates
/// consistently with the list-row stagger.
class _ScrollReveal extends StatefulWidget {
  final Widget child;
  const _ScrollReveal({required this.child});

  @override
  State<_ScrollReveal> createState() => _ScrollRevealState();
}

class _ScrollRevealState extends State<_ScrollReveal> {
  bool _revealed = false;
  ScrollPosition? _position;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pos = Scrollable.maybeOf(context)?.position;
    if (!identical(pos, _position)) {
      _position?.removeListener(_check);
      _position = pos;
      _position?.addListener(_check);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    _position?.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (_revealed || !mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final vh = MediaQuery.of(context).size.height;
    if (top < vh * 0.92) {
      setState(() => _revealed = true);
      _position?.removeListener(_check);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSlide(
      offset: _revealed ? Offset.zero : const Offset(0, 0.05),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: _revealed ? 1 : 0,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// Format a Color as "#RRGGBB" (the style-op wire format).
String _hexOfColor(Color c) =>
    '#${(c.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Parse "#RRGGBB" to a Color, else null. Backs the node-scoped accent.
Color? _parseHexColor(dynamic v) {
  if (v is! String) return null;
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(v.trim());
  if (m == null) return null;
  return Color(int.parse(m.group(1)!, radix: 16) | 0xFF000000);
}

/// The owner's one-tap mood picker (ProfileHeader status chip). Curated
/// emoji+label moods in a wrap, a free-text field for anything else, and a
/// clear option when a status is set. Selection pops the sheet and hands the
/// final string (or null = clear) to [onPick]; the caller owns persistence.
class _MoodPickerSheet extends StatefulWidget {
  final DesignTokens tokens;
  final String current;
  final void Function(String? value) onPick;

  const _MoodPickerSheet({
    required this.tokens,
    required this.current,
    required this.onPick,
  });

  static const moods = [
    '✨ feeling creative',
    '☕ running on coffee',
    '🎧 vibing',
    '📚 lost in a book',
    '💪 locked in',
    '🌙 night owl mode',
    '🥳 celebrating',
    '😌 recharging',
    '🧳 traveling',
    '🌧️ cozy day',
    '🔥 on a roll',
    '🫠 surviving',
  ];

  @override
  State<_MoodPickerSheet> createState() => _MoodPickerSheetState();
}

class _MoodPickerSheetState extends State<_MoodPickerSheet> {
  late final TextEditingController _custom = TextEditingController(
    // Prefill only a CUSTOM current status (not a curated one) for editing.
    text: _MoodPickerSheet.moods.contains(widget.current) ? '' : widget.current,
  );

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _finish(String? value) {
    Navigator.of(context).pop();
    widget.onPick(value);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tokens;

    return SafeArea(
      child: Padding(
        // Keep the field above the keyboard.
        padding: EdgeInsets.fromLTRB(
          20,
          4,
          20,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'How are you feeling?',
              style: tok.bodyStyle('lg', weight: 'semibold', color: tok.text),
            ),
            SizedBox(height: tok.space('snug')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final m in _MoodPickerSheet.moods)
                  ChoiceChip(
                    label: Text(m),
                    selected: widget.current == m,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => _finish(m),
                  ),
              ],
            ),
            SizedBox(height: tok.space('normal')),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _custom,
                    maxLength: 80,
                    decoration: const InputDecoration(
                      hintText: 'Or say it your way…',
                      counterText: '',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (v) {
                      final t = v.trim();
                      if (t.isNotEmpty) _finish(t);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final t = _custom.text.trim();
                    if (t.isNotEmpty) _finish(t);
                  },
                  child: const Text('Set'),
                ),
              ],
            ),
            if (widget.current.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _finish(null),
                  icon: const Icon(Icons.clear, size: 16),
                  label: const Text('Clear status'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Add sheet for the Currently component: pick a kind, name the thing, and
/// the server resolves real cover art. Pops immediately on Add (the wall
/// updates when the state broadcast lands).
class _CurrentlyAddSheet extends StatefulWidget {
  final DesignTokens tokens;
  final List<(String, String, String)> kinds;
  final void Function(String kind, String title) onAdd;

  const _CurrentlyAddSheet({
    required this.tokens,
    required this.kinds,
    required this.onAdd,
  });

  @override
  State<_CurrentlyAddSheet> createState() => _CurrentlyAddSheetState();
}

class _CurrentlyAddSheetState extends State<_CurrentlyAddSheet> {
  final TextEditingController _title = TextEditingController();
  String _kind = 'book';

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _submit() {
    final t = _title.text.trim();
    if (t.isEmpty) return;
    Navigator.of(context).pop();
    widget.onAdd(_kind, t);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tokens;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          4,
          20,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'What are you into right now?',
              style: tok.bodyStyle('lg', weight: 'semibold', color: tok.text),
            ),
            SizedBox(height: tok.space('snug')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (kind, emoji, label) in widget.kinds)
                  ChoiceChip(
                    label: Text('$emoji $label'),
                    selected: _kind == kind,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _kind = kind),
                  ),
              ],
            ),
            SizedBox(height: tok.space('normal')),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _title,
                    autofocus: true,
                    maxLength: 120,
                    decoration: const InputDecoration(
                      hintText: 'Title – the cover art finds itself',
                      counterText: '',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Add')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Emoji grid for the StickerWall — one tap leaves the sticker.
class _StickerPickerSheet extends StatelessWidget {
  final DesignTokens tokens;
  final void Function(String emoji) onPick;

  const _StickerPickerSheet({required this.tokens, required this.onPick});

  static const stickers = [
    '❤️',
    '🔥',
    '✨',
    '⭐',
    '🫶',
    '👋',
    '😂',
    '🥹',
    '😍',
    '🤘',
    '💯',
    '🎉',
    '🌈',
    '🌙',
    '🍀',
    '⚡',
    '🦋',
    '🌻',
    '👀',
    '🤍',
    '💫',
    '🫡',
    '🍕',
    '🏆',
  ];

  @override
  Widget build(BuildContext context) {
    final tok = tokens;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Leave a sticker',
              style: tok.bodyStyle('lg', weight: 'semibold', color: tok.text),
            ),
            SizedBox(height: tok.space('snug')),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final e in stickers)
                  InkWell(
                    onTap: () {
                      Navigator.of(context).pop();
                      onPick(e);
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(e, style: const TextStyle(fontSize: 26)),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
