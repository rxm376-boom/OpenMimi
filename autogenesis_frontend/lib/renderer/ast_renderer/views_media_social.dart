part of '../ast_renderer.dart';

// Private widgets behind media, place, member, role, guestbook and reviews components.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

// ============================================================================
// HOVER ROW — subtle background highlight on pointer hover (table rows).
// ============================================================================

// Horizontal scroller with dynamic edge fades: a soft fade appears on whichever
// side(s) have more content off-screen and clears at each end — the mobile-native
// "there's more this way" affordance for scrollable tab bars and wide tables.
// (Desktop browsers already draw a real scrollbar on overflow, so this just
// closes the mobile gap.) No persistent chrome; the fade only shows when needed.
// A calendar event paired with its parsed local datetime and whether the
// source carried a time-of-day (so untimed all-day events don't render "12:00
// AM"). Records group by day, sort by `when`, and show `_fmtTime` when timed.
typedef _CalEvent = ({Map rec, DateTime when, bool hasTime});

// Owner-only role assignment surface. Loads members once, shows a role dropdown
// per person that writes through to the server.
/// Tappable field that picks ONE real signed-in member (MemberPicker). Loads
/// the live member list once, shows the selected member's name, and opens a
/// sheet to choose. Reports the chosen member's ID via [onPick].
// ============================================================================
// PLACE INPUT FIELD — debounced type-ahead over the host's place lookup.
//
// Suggestions render INLINE, in-tree, directly under the field — never in a
// route or an Overlay entry. That is not a style choice: a Modal is a hoisted
// OverlayEntry above every Navigator route (see _ModalOverlayState), so a
// route-based dropdown opened inside one paints behind the card. An in-tree
// list is correct in every host with no navigator plumbing at all.
//
// Query text and results are STATE-LOCAL and unaddressable by design: nothing
// in the AST can read what the user half-typed. Only the picked place crosses
// into $local/$state, through the node's bind.
// ============================================================================
class _PlaceInputField extends StatefulWidget {
  final DesignTokens tok;
  final EphemeralStore ephemeral;
  final String pathKey;
  final String current;
  final String placeholder;
  final Future<List<Map<String, dynamic>>?> Function(String) search;
  final void Function(Map<String, dynamic> place) onPick;

  const _PlaceInputField({
    super.key,
    required this.tok,
    required this.ephemeral,
    required this.pathKey,
    required this.current,
    required this.placeholder,
    required this.search,
    required this.onPick,
  });

  @override
  State<_PlaceInputField> createState() => _PlaceInputFieldState();
}

class _PlaceInputFieldState extends State<_PlaceInputField> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.current,
  );
  final FocusNode _focus = FocusNode();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = const [];
  bool _loading = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void didUpdateWidget(_PlaceInputField old) {
    super.didUpdateWidget(old);
    // Same reconcile rule as _BoundTextField, for the same reason: adopt the
    // confirmed value only when it genuinely diverges AND the user isn't in the
    // field, so a server echo can never yank the caret mid-word.
    if (widget.current != old.current &&
        widget.current != _ctrl.text &&
        !_focus.hasFocus) {
      _ctrl.text = widget.current;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    if (q.trim().length < 3) {
      setState(() {
        _results = const [];
        _loading = false;
        _failed = false;
      });
      return;
    }
    setState(() => _loading = true);
    // 420ms. 280 was tuned for how typing FEELS, not for how long the
    // geocoder actually takes: a full street address runs 1-2.5s upstream, so
    // a short debounce merely stacks four in-flight requests whose earlier
    // answers the sequence guard below throws away. Fewer, later requests make
    // the field feel FASTER, because the one that survives is the one that
    // matters. The server keeps its own 3-char floor -- a paste is not a
    // keystroke and skips the debounce entirely.
    _debounce = Timer(const Duration(milliseconds: 420), () async {
      final mine = ++_seq;
      final r = await widget.search(q);
      // Out-of-order guard: a slow request for "dri" must not overwrite the
      // results of a later, more specific "driftwood".
      if (!mounted || mine != _seq) return;
      setState(() {
        _loading = false;
        // null means the lookup FAILED; an empty list means the geocoder had
        // no matches. Only the second should clear anything. The newest query
        // is always the longest and most timeout-prone, so treating a failure
        // as "no matches" is how a field that had shown good suggestions for
        // every prefix went blank on the final keystroke of a full street
        // address and read as never having worked at all.
        if (r == null) {
          _failed = true;
        } else {
          _failed = false;
          _results = r;
        }
      });
    });
  }

  void _pick(Map<String, dynamic> place) {
    _debounce?.cancel();
    _focus.unfocus();
    _ctrl.text = (place['name'] ?? place['formatted'] ?? '').toString();
    setState(() {
      _results = const [];
      _loading = false;
      _failed = false;
    });
    widget.onPick(place);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    OutlineInputBorder border(Color c) => OutlineInputBorder(
      borderRadius: tok.brFor('control'),
      borderSide: BorderSide(color: c),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _ctrl,
          focusNode: _focus,
          onChanged: _onChanged,
          textInputAction: TextInputAction.search,
          style: tok.bodyStyle('md'),
          decoration: InputDecoration(
            hintText: widget.placeholder,
            hintStyle: tok.bodyStyle('md', color: tok.textMuted),
            isDense: true,
            filled: true,
            fillColor: tok.surfaceInset,
            prefixIcon: Icon(
              Icons.place_outlined,
              size: 18,
              color: tok.accentInk,
            ),
            suffixIcon: _loading
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: tok.accent,
                      ),
                    ),
                  )
                : (_ctrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(
                            Icons.close,
                            size: 18,
                            color: tok.textMuted,
                          ),
                          onPressed: () {
                            _ctrl.clear();
                            _onChanged('');
                          },
                        )),
            border: border(tok.border),
            enabledBorder: border(tok.border),
            focusedBorder: border(tok.accent),
            contentPadding: EdgeInsets.symmetric(
              horizontal: tok.space('snug'),
              vertical: tok.space('snug'),
            ),
          ),
        ),
        // Quiet and inline, and only when there is nothing better to show —
        // a stale-but-useful list beats an apology, hence the _results gate.
        if (_failed && _results.isEmpty && !_loading)
          Padding(
            padding: EdgeInsets.only(top: tok.space('xtight')),
            child: Text(
              "Couldn't reach place search – type the address and carry on.",
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ),
        if (_results.isNotEmpty)
          Container(
            margin: EdgeInsets.only(top: tok.space('xtight')),
            constraints: const BoxConstraints(maxHeight: 260),
            decoration: BoxDecoration(
              color: tok.surface,
              // A list, not a field: on a pill theme the control radius made
              // the suggestions a giant pill (WALK-LOG Journey 30).
              borderRadius: tok.brFor('card'),
              border: Border.all(color: tok.border),
              boxShadow: tok.elevation(2),
            ),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: _results.length,
              itemBuilder: (_, i) {
                final p = _results[i];
                final name = (p['name'] ?? '').toString();
                final address = (p['address'] ?? '').toString();
                return InkWell(
                  onTap: () => _pick(p),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tok.space('snug'),
                      vertical: tok.space('tight'),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.place_outlined,
                          size: 16,
                          color: tok.textMuted,
                        ),
                        SizedBox(width: tok.space('snug')),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tok.bodyStyle('sm', weight: 'semibold'),
                              ),
                              if (address.isNotEmpty)
                                Text(
                                  address,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tok.bodyStyle(
                                    'xs',
                                    color: tok.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _MemberPickerField extends StatefulWidget {
  final DesignTokens tok;
  final Future<List<Map<String, dynamic>>> Function() loadMembers;
  final String selectedId;
  final String placeholder;
  final void Function(String memberId) onPick;

  const _MemberPickerField({
    required this.tok,
    required this.loadMembers,
    required this.selectedId,
    required this.placeholder,
    required this.onPick,
  });

  @override
  State<_MemberPickerField> createState() => _MemberPickerFieldState();
}

class _MemberPickerFieldState extends State<_MemberPickerField> {
  List<Map<String, dynamic>> _members = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final m = await widget.loadMembers();
    if (mounted) setState(() => _members = m);
  }

  String _memberName(Map<String, dynamic> m) =>
      '${m['signature_name'] ?? m['name'] ?? 'Member'}';

  // list_members keys the roster on "user_id" (account id or participant
  // token) — the same key member_roles and $member.<ref> resolve on. "id" is
  // tolerated for any legacy shape. Reading the wrong key here once made every
  // pick report the string "null", so _nameFor matched the first roster entry
  // (the owner) and every voter saw their own/owner's name no matter whom they
  // tapped — keep this helper the single place the id is read.
  String _memberId(Map<String, dynamic> m) =>
      '${m['user_id'] ?? m['id'] ?? ''}';

  String _nameFor(String id) {
    if (id.isEmpty) return '';
    for (final m in _members) {
      if (_memberId(m) == id) return _memberName(m);
    }
    return '';
  }

  void _openSheet(BuildContext context) {
    showAdaptiveSheet<void>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      maxWidth: 380,
      maxHeight: 520,
      builder: (sheetCtx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final m in _members)
              ListTile(
                leading: CircleAvatar(
                  child: Text(_memberName(m).characters.first.toUpperCase()),
                ),
                title: Text(_memberName(m)),
                subtitle: m['role'] != null ? Text('${m['role']}') : null,
                onTap: () {
                  Navigator.pop(sheetCtx);
                  widget.onPick(_memberId(m));
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final selName = _nameFor(widget.selectedId);
    return InkWell(
      onTap: _members.isEmpty ? null : () => _openSheet(context),
      borderRadius: tok.brFor('control'),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('snug'),
        ),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('control'),
          border: Border.all(color: tok.border),
        ),
        child: Row(
          children: [
            Icon(Icons.person_outline, size: 18, color: tok.textMuted),
            SizedBox(width: tok.space('tight')),
            Expanded(
              child: Text(
                selName.isNotEmpty ? selName : widget.placeholder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle(
                  'md',
                  color: selName.isNotEmpty ? tok.text : tok.textFaint,
                ),
              ),
            ),
            Icon(Icons.expand_more, size: 20, color: tok.textMuted),
          ],
        ),
      ),
    );
  }
}

// Owner-fillable video slot: upload a file (via the host hook) OR paste a
// YouTube/video link. Either way the resulting url is written to the bind.
/// Compact relative time for feed/entry rows ("just now", "5m", "3h", "2d",
/// then a plain date). Presentation-only; used by Guestbook.
String _relTimeCompact(dynamic iso) {
  final s = iso?.toString() ?? '';
  final dt = DateTime.tryParse(s);
  if (dt == null) return '';
  final diff = DateTime.now().toUtc().difference(dt.toUtc());
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  return '${dt.month}/${dt.day}/${dt.year}';
}

/// Renders a resolved media reference.
///
/// On web with a provider `embed_url` this is the provider's own player in an
/// iframe — a Spotify embed plays the full track for a signed-in Premium
/// viewer, YouTube plays the real video. Everywhere else it's our own card:
/// artwork, title, artist, the 30s preview (which we source from Apple, since
/// Spotify's preview_url has returned null for new apps since Nov 2024), and an
/// open-out to the provider app. See media_embed_stub.embedInlineSupported for
/// why native deliberately does not get the iframe.
class _MediaCardView extends StatelessWidget {
  final DesignTokens tok;
  final Map<String, String> ref;
  final String variant;
  final bool live;

  /// The provider iframe is mounted ONLY when this is true — see the note in
  /// _mediaCard about DOM platform views swallowing pointer events.
  final bool activated;

  /// null when activation is disallowed (edit mode), which keeps the poster
  /// inert so overlaying controls stay tappable.
  final VoidCallback? onActivate;
  final VoidCallback onOpen;

  const _MediaCardView({
    required this.tok,
    required this.ref,
    required this.variant,
    required this.live,
    required this.activated,
    required this.onActivate,
    required this.onOpen,
  });

  // Whether the provider's own iframe/WebView player is the right thing here.
  //
  // On web: always, when there's an embed url.
  // On native: still yes for VIDEO providers — a YouTube or Vimeo embed plays
  // fine in a WebView, which is exactly how VideoEmbed has always worked. The
  // exception is Spotify, whose embed needs a browser session signed into
  // Premium; in an app WebView nobody is, so it renders a login wall dressed
  // as a player. Those fall through to our own card, which has real artwork,
  // a preview that actually plays, and a hand-off to the installed app.
  bool get _canEmbed {
    if (ref['embed_url']!.isEmpty) return false;
    if (media_embed.embedInlineSupported) return true;
    return ref['provider'] != 'spotify';
  }

  @override
  Widget build(BuildContext context) {
    if (_canEmbed && activated) {
      return ClipRRect(
        borderRadius: tok.brFor('card'),
        // Spotify's compact player is 152px; a video wants room to breathe.
        child: media_embed.buildEmbedView(
          ref['embed_url']!,
          ref['kind'] == 'video' ? 220 : 152,
        ),
      );
    }
    // A player is available but not mounted yet: show the poster it would have
    // shown anyway. Visually this is what the provider's own pre-roll looks
    // like, so nothing regresses — it just isn't an iframe until asked.
    if (_canEmbed) return _poster(context);
    return variant == 'row' ? _row(context) : _hero(context);
  }

  Widget _poster(BuildContext context) {
    final art = ref['artwork']!;
    return ClipRRect(
      borderRadius: tok.brFor('card'),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (art.isEmpty)
              Container(color: tok.surfaceInset)
            else
              CachedNetworkImage(
                imageUrl: art,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => Container(color: tok.surfaceInset),
                placeholder: (_, __) => Container(color: tok.surfaceInset),
              ),
            // Scrim: the title and controls sit over someone else's artwork,
            // which we don't control the brightness of.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x73000000), Color(0x1A000000), Color(0x8C000000)],
                  stops: [0.0, 0.45, 1.0],
                ),
              ),
            ),
            if (ref['title']!.isNotEmpty)
              Positioned(
                left: 12,
                right: 56,
                top: 10,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      ref['title']!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (ref['subtitle']!.isNotEmpty)
                      Text(
                        ref['subtitle']!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                  ],
                ),
              ),
            if (onActivate != null)
              Center(
                child: Material(
                  color: Colors.black45,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onActivate,
                    child: const Padding(
                      padding: EdgeInsets.all(10),
                      child: Icon(Icons.play_arrow_rounded,
                          size: 40, color: Colors.white),
                    ),
                  ),
                ),
              ),
            if (ref['url']!.isNotEmpty)
              Positioned(
                right: 10,
                bottom: 10,
                child: Material(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: onOpen,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      child: Text(
                        _openLabel,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _artwork(double size, {BorderRadius? radius}) {
    final url = ref['artwork']!;
    final fallback = Container(
      width: size,
      height: size,
      color: tok.surfaceInset,
      child: Icon(
        ref['kind'] == 'video' ? Icons.play_circle_outline : Icons.music_note,
        size: size * 0.4,
        color: tok.textFaint,
      ),
    );

    return ClipRRect(
      borderRadius: radius ?? tok.brFor('control'),
      child: url.isEmpty
          ? fallback
          : CachedNetworkImage(
              imageUrl: url,
              width: size,
              height: size,
              fit: BoxFit.cover,
              // A dead artwork url must never become a broken-image glyph on
              // someone's profile — fall back to the designed placeholder.
              errorWidget: (_, __, ___) => fallback,
              placeholder: (_, __) => fallback,
            ),
    );
  }

  Widget _titleBlock({required bool center}) {
    return Column(
      crossAxisAlignment:
          center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (live) ...[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: tok.accent,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: tok.space('xtight')),
              Text(
                'Listening now',
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
        ],
        Text(
          ref['title']!,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: center ? TextAlign.center : TextAlign.start,
          style: tok.bodyStyle('md', weight: 'semibold'),
        ),
        if (ref['subtitle']!.isNotEmpty) ...[
          SizedBox(height: tok.space('xtight')),
          Text(
            ref['subtitle']!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: center ? TextAlign.center : TextAlign.start,
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ],
      ],
    );
  }

  Widget _controls() {
    final preview = ref['preview_url']!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (preview.isNotEmpty) ...[
          _MediaPreviewButton(tok: tok, url: preview),
          SizedBox(width: tok.space('tight')),
        ],
        if (ref['url']!.isNotEmpty)
          TextButton.icon(
            onPressed: onOpen,
            icon: const Icon(Icons.open_in_new, size: 14),
            label: Text(_openLabel, style: tok.bodyStyle('sm')),
          ),
      ],
    );
  }

  String get _openLabel {
    switch (ref['provider']) {
      case 'spotify':
        return 'Open in Spotify';
      case 'apple':
        return 'Open in Apple Music';
      case 'youtube':
        return 'Watch on YouTube';
      case 'soundcloud':
        return 'Open in SoundCloud';
      case 'vimeo':
        return 'Watch on Vimeo';
      default:
        return 'Open';
    }
  }

  Widget _hero(BuildContext context) {
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _artwork(72),
          SizedBox(width: tok.space('snug')),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _titleBlock(center: false),
                SizedBox(height: tok.space('tight')),
                _controls(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context) {
    return Padding(
      padding: tok.padSymmetric(v: 'tight'),
      child: Row(
        children: [
          _artwork(40),
          SizedBox(width: tok.space('snug')),
          Expanded(child: _titleBlock(center: false)),
          if (ref['preview_url']!.isNotEmpty)
            _MediaPreviewButton(tok: tok, url: ref['preview_url']!),
        ],
      ),
    );
  }
}

/// A 30-second preview button. Deliberately small and self-contained: it owns
/// one just_audio player and disposes it, so a page with several MediaCards
/// doesn't leak players. Playback state is per-device visual state and is
/// never synced.
class _MediaPreviewButton extends StatefulWidget {
  final DesignTokens tok;
  final String url;

  const _MediaPreviewButton({required this.tok, required this.url});

  @override
  State<_MediaPreviewButton> createState() => _MediaPreviewButtonState();
}

class _MediaPreviewButtonState extends State<_MediaPreviewButton> {
  ja.AudioPlayer? _player;
  bool _playing = false;
  bool _loading = false;

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    final p = _player ??= ja.AudioPlayer();

    if (_playing) {
      await p.pause();
      if (mounted) setState(() => _playing = false);
      return;
    }

    setState(() => _loading = true);
    try {
      if (p.audioSource == null) {
        await p.setUrl(widget.url);
        // Reset to the top when the clip ends, so a second tap replays it
        // instead of doing nothing.
        p.playerStateStream.listen((s) {
          if (s.processingState == ja.ProcessingState.completed && mounted) {
            p.seek(Duration.zero);
            p.pause();
            setState(() => _playing = false);
          }
        });
      }
      await p.play();
      if (mounted) setState(() => _playing = true);
    } catch (_) {
      // A dead preview url is not worth an error state on someone's profile —
      // the open-out button beside this one still works.
      if (mounted) setState(() => _playing = false);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return IconButton(
      onPressed: _loading ? null : _toggle,
      tooltip: _playing ? 'Pause preview' : 'Play 30s preview',
      icon: _loading
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: tok.accent),
            )
          : Icon(
              _playing
                  ? Icons.pause_circle_filled
                  : Icons.play_circle_fill,
              size: 32,
              color: tok.accentInk,
            ),
    );
  }
}

/// Owner add/replace flow for a MediaCard: paste any music or video link, or
/// just type a song name. The SERVER resolves it — this view never inspects
/// the input, which is why it can accept "rope rod wave" and a Spotify URL
/// through the same field.
class _MediaLinkAddView extends StatefulWidget {
  final DesignTokens tok;
  final String kind;
  final String label;
  final void Function(String input) onResolve;
  final VoidCallback? onExit;

  const _MediaLinkAddView({
    required this.tok,
    required this.kind,
    required this.label,
    required this.onResolve,
    this.onExit,
  });

  @override
  State<_MediaLinkAddView> createState() => _MediaLinkAddViewState();
}

class _MediaLinkAddViewState extends State<_MediaLinkAddView> {
  final TextEditingController _input = TextEditingController();
  bool _open = false;
  bool _busy = false;
  Timer? _busyTimer;

  @override
  void dispose() {
    _busyTimer?.cancel();
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _input.text.trim();
    if (v.isEmpty) return;
    widget.onResolve(v);
    setState(() => _busy = true);
    // On success the resolved ref arrives over the channel and replaces this
    // widget entirely, so this timer never fires. It exists for the failure
    // path, where nothing comes back and a spinner would otherwise sit here
    // forever.
    _busyTimer?.cancel();
    _busyTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) setState(() => _busy = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final isVideo = widget.kind == 'video';

    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: _busy
          ? Row(
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: tok.space('snug')),
                Text(
                  'Finding it…',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ],
            )
          : _open
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _input,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _submit(),
                      style: tok.bodyStyle('sm'),
                      decoration: InputDecoration(
                        hintText: isVideo
                            ? 'Paste a YouTube or Vimeo link'
                            : 'Paste a Spotify, Apple Music or YouTube link',
                        helperText: isVideo
                            ? null
                            : '…or just type a song name',
                        filled: true,
                        fillColor: tok.surface,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    SizedBox(height: tok.space('snug')),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => setState(() => _open = false),
                          child: const Text('Cancel'),
                        ),
                        SizedBox(width: tok.space('tight')),
                        FilledButton(
                          onPressed: _submit,
                          child: const Text('Add'),
                        ),
                      ],
                    ),
                  ],
                )
              // RENDER-PLAN part 2: "Add a link" and the close drop under the
              // label on a narrow card at large text (17px over at 3.1x).
              : _besideOrUnder(
                  tok,
                  lead: Row(
                    children: [
                      Icon(
                        isVideo ? Icons.play_circle_outline : Icons.music_note,
                        size: 24,
                        color: tok.accentInk,
                      ),
                      SizedBox(width: tok.space('snug')),
                      Expanded(
                        child: Text(
                          widget.label,
                          style: tok.bodyStyle('sm', weight: 'semibold'),
                        ),
                      ),
                    ],
                  ),
                  trailing: [
                    FilledButton.icon(
                      onPressed: () => setState(() => _open = true),
                      icon: const Icon(Icons.add_link, size: 16),
                      label: const Text('Add a link'),
                    ),
                    if (widget.onExit != null)
                      IconButton(
                        icon: Icon(Icons.close, size: 18, color: tok.textMuted),
                        tooltip: 'Keep what\'s there',
                        onPressed: widget.onExit,
                      ),
                  ],
                ),
    );
  }
}

/// Owner add/replace flow for a bound AudioPlayer (the "profile song" slot):
/// upload an audio file, or paste a DIRECT audio link. Writes through the
/// gated owner-field path via [onWrite].
class _AudioAddView extends StatefulWidget {
  final DesignTokens tok;
  final String label;
  final Future<String?> Function(String accept)? onPickFile;
  final void Function(String url) onWrite;
  final VoidCallback? onExit;

  const _AudioAddView({
    required this.tok,
    required this.label,
    required this.onPickFile,
    required this.onWrite,
    this.onExit,
  });

  @override
  State<_AudioAddView> createState() => _AudioAddViewState();
}

class _AudioAddViewState extends State<_AudioAddView> {
  final TextEditingController _link = TextEditingController();
  bool _uploading = false;
  bool _linkMode = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _upload() async {
    if (widget.onPickFile == null) return;
    setState(() => _uploading = true);
    final url = await widget.onPickFile!('audio');
    if (!mounted) return;
    setState(() => _uploading = false);
    if (url != null && url.isNotEmpty) widget.onWrite(url);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: _uploading
          ? Row(
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: tok.space('snug')),
                Text(
                  'Uploading…',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ],
            )
          : _linkMode
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _link,
                  autofocus: true,
                  style: tok.bodyStyle('sm'),
                  decoration: InputDecoration(
                    hintText: 'Paste a direct audio link (.mp3, .m4a…)',
                    filled: true,
                    fillColor: tok.surface,
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                SizedBox(height: tok.space('snug')),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => setState(() => _linkMode = false),
                      child: const Text('Cancel'),
                    ),
                    SizedBox(width: tok.space('tight')),
                    FilledButton(
                      onPressed: () {
                        final u = _link.text.trim();
                        if (u.isNotEmpty) widget.onWrite(u);
                      },
                      child: const Text('Use this link'),
                    ),
                  ],
                ),
              ],
            )
          // RENDER-PLAN: label, two buttons and a close in one Row needed
          // ~340px and overflowed by 101px in a 238px card. The buttons now sit
          // beside the label when they fit and under it when they do not.
          : Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: tok.space('tight'),
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.music_note, size: 24, color: tok.accentInk),
                    SizedBox(width: tok.space('snug')),
                    Flexible(
                      child: Text(
                        widget.label,
                        style: tok.bodyStyle('sm', weight: 'semibold'),
                      ),
                    ),
                  ],
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () => setState(() => _linkMode = true),
                      child: const Text('Paste link'),
                    ),
                    SizedBox(width: tok.space('tight')),
                    FilledButton.icon(
                      onPressed: _upload,
                      icon: const Icon(Icons.upload, size: 16),
                      label: const Text('Upload'),
                    ),
                    if (widget.onExit != null)
                      IconButton(
                        icon: Icon(Icons.close, size: 18, color: tok.textMuted),
                        tooltip: 'Keep current song',
                        onPressed: widget.onExit,
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

/// The Guestbook's chrome: title row, sign box, and the entries. Signing
/// fires [onSign] (the reserved __guestbook_sign__ intent); the entry list
/// arrives back through normal state sync, so this view stays stateless
/// about data and only owns the draft text.
class _GuestbookView extends StatefulWidget {
  final DesignTokens tok;
  final String title;
  /// The title as the renderer draws it (tap-to-edit for the host in
  /// Make it yours); plain [title] when absent.
  final Widget? titleWidget;
  final String placeholder;
  final List<Map<String, dynamic>> entries;
  final Widget? emptyWidget;
  final bool isOwner;
  final void Function(String text) onSign;
  final void Function(String id)? onDelete;
  final void Function(String id)? onReport;
  final void Function(String id)? onRemoveOwn;
  final String callerId;

  /// COMPONENT-CONTRACT-PLAN §5: the guestbook's look – card (the default),
  /// notes (each note on its own slip) or open (no card, a running list).
  /// Signing, removing and reporting are the same in every look.
  final String preset;

  const _GuestbookView({
    required this.tok,
    required this.title,
    this.titleWidget,
    required this.placeholder,
    required this.entries,
    required this.emptyWidget,
    required this.isOwner,
    required this.onSign,
    this.onDelete,
    this.onReport,
    this.onRemoveOwn,
    this.callerId = '',
    this.preset = 'card',
  });

  @override
  State<_GuestbookView> createState() => _GuestbookViewState();
}

class _GuestbookViewState extends State<_GuestbookView> {
  final TextEditingController _draft = TextEditingController();
  // The composer stays tucked behind a button until the visitor chooses to
  // sign — a professional, no-bare-input surface. Renderer-owned ephemeral
  // state (never synced), like the Currently/StickerWall add sheets.
  bool _composing = false;
  // The words sent and not yet seen back. The note stays in the box until
  // it lands among the entries: a guest without an account is asked to sign
  // in AFTER writing (an account is the rule, owner Sep 25 2026), and
  // clearing on the tap threw the note away – on a surprise 60th, the gift
  // (WALK-LOG Journey 37, Found broken 3).
  String? _pending;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _sign() {
    final text = _draft.text.trim();
    if (text.isEmpty) return;
    _pending = text;
    widget.onSign(text);
  }

  @override
  void didUpdateWidget(covariant _GuestbookView old) {
    super.didUpdateWidget(old);
    final sent = _pending;
    if (sent != null && widget.entries.any((e) => '${e['text'] ?? ''}'.trim() == sent)) {
      _pending = null;
      _draft.clear();
      _composing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final preset = widget.preset;
    final headingRow = Row(
      children: [
        Icon(Icons.menu_book_outlined, size: 18, color: tok.accentInk),
        SizedBox(width: tok.space('tight')),
        // RENDER-PLAN: the title takes the room and wraps; the count
        // stays at the end.
        Expanded(
          child: widget.titleWidget ??
              Text(
                widget.title.isEmpty ? 'Guestbook' : widget.title,
                style: tok.headingStyle('h3'),
              ),
        ),
        Text(
          widget.entries.isEmpty ? '' : '${widget.entries.length}',
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
      ],
    );
    final composer = !_composing
        ? Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => setState(() => _composing = true),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('Sign the guestbook'),
            ),
          )
        : Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _draft,
                  autofocus: true,
                  maxLength: 500,
                  style: tok.bodyStyle('sm'),
                  onSubmitted: (_) => _sign(),
                  decoration: InputDecoration(
                    hintText: widget.placeholder.isEmpty
                        ? 'Leave a note…'
                        : widget.placeholder,
                    counterText: '',
                    filled: true,
                    fillColor: tok.surfaceInset,
                    border: OutlineInputBorder(
                      borderRadius: tok.brFor('card'),
                    ),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(width: tok.space('tight')),
              FilledButton(onPressed: _sign, child: const Text('Sign')),
            ],
          );

    Widget entry(Map<String, dynamic> e) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                (e['name'] ?? 'Guest').toString(),
                style: tok.bodyStyle('sm', weight: 'semibold'),
              ),
              SizedBox(width: tok.space('tight')),
              Text(
                _relTimeCompact(e['created_at']),
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
              const Spacer(),
              // Host: remove any entry. The writer: remove their
              // own. Everyone else: report it.
              if (e['id'] != null &&
                  widget.isOwner &&
                  widget.onDelete != null)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => widget.onDelete!('${e['id']}'),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close,
                      size: 14,
                      color: tok.textMuted,
                    ),
                  ),
                )
              else if (e['id'] != null &&
                  widget.callerId.isNotEmpty &&
                  '${e['created_by'] ?? ''}' == widget.callerId &&
                  widget.onRemoveOwn != null)
                Tooltip(
                  message: 'Remove your entry',
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => widget.onRemoveOwn!('${e['id']}'),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close,
                        size: 14,
                        color: tok.textMuted,
                      ),
                    ),
                  ),
                )
              else if (e['id'] != null &&
                  !widget.isOwner &&
                  widget.onReport != null)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => widget.onReport!('${e['id']}'),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.flag_outlined,
                      size: 13,
                      color: tok.textMuted,
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          Text(
            (e['text'] ?? '').toString(),
            style: tok.bodyStyle('sm'),
          ),
        ],
      );

    final Widget notes;
    if (widget.entries.isEmpty) {
      notes = widget.emptyWidget ??
          Padding(
            padding: tok.pad('normal'),
            child: Center(
              child: Text(
                'No notes yet – be the first to sign.',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ),
          );
    } else if (preset == 'notes') {
      // NOTES: each note on its own slip, two side by side where there is room.
      notes = LayoutBuilder(
        builder: (context, c) {
          final gap = tok.space('snug');
          final scale = MediaQuery.textScalerOf(context).scale(1);
          final two = c.maxWidth.isFinite && c.maxWidth >= 480 * scale;
          final width = !c.maxWidth.isFinite ? null : (two ? (c.maxWidth - gap) / 2 : c.maxWidth);
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final e in widget.entries)
                Container(
                  width: width,
                  padding: tok.pad('snug'),
                  decoration: BoxDecoration(
                    color: tok.toneSoft('accent'),
                    borderRadius: tok.brFor('control'),
                  ),
                  child: entry(e),
                ),
            ],
          );
        },
      );
    } else if (preset == 'open') {
      // OPEN: a running list, a rule between each note.
      notes = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < widget.entries.length; i++) ...[
            if (i > 0) Divider(height: tok.space('normal'), color: tok.hairline),
            entry(widget.entries[i]),
          ],
        ],
      );
    } else {
      notes = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in widget.entries)
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('snug')),
              child: entry(e),
            ),
        ],
      );
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        headingRow,
        SizedBox(height: tok.space('snug')),
        composer,
        SizedBox(height: tok.space('normal')),
        notes,
      ],
    );
    if (preset != 'card') return body;
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: body,
    );
  }
}

/// The Reviews component's chrome: average header, review cards, and the
/// "Leave a review" composer dialog. Submitting fires [onSubmit] (the
/// reserved __review_submit__ intent); the entries arrive back through
/// normal state sync, so this view stays stateless about data.
class _ReviewsView extends StatelessWidget {
  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final String ctaLabel;
  final List<Map<String, dynamic>> entries;
  final int count;
  final double avg;
  final Widget? emptyWidget;
  final bool isOwner;
  // Owner or co-host: reviews are the guests' verdict, so no composer (the
  // server refuses a host's review too).
  final bool isHost;
  final void Function(int stars, String text) onSubmit;
  final void Function(String id)? onDelete;
  final void Function(String id)? onReport;

  const _ReviewsView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.ctaLabel,
    required this.entries,
    required this.count,
    required this.avg,
    required this.emptyWidget,
    required this.isOwner,
    required this.isHost,
    required this.onSubmit,
    this.onDelete,
    this.onReport,
  });

  Widget _stars(num value, {double size = 14}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            i <= value.round() ? Icons.star : Icons.star_border,
            size: size,
            color: tok.toneInk('warning'),
          ),
      ],
    );
  }

  void _openComposer(BuildContext context) {
    showDialog<void>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      builder: (ctx) => _ReviewComposerDialog(tok: tok, onSubmit: onSubmit),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.star, size: 18, color: tok.toneInk('warning')),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: titleEdit?.call(title.isEmpty ? 'Reviews' : title, tok.headingStyle('h3')) ??
                    Text(
                      title.isEmpty ? 'Reviews' : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tok.headingStyle('h3'),
                    ),
              ),
              if (count > 0)
                Text(
                  '★ ${avg.toStringAsFixed(1)} · $count',
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
          if (entries.isEmpty)
            emptyWidget ??
                Padding(
                  padding: tok.pad('normal'),
                  child: Center(
                    child: Text(
                      isHost ? 'No reviews yet.' : 'No reviews yet – be the first.',
                      style: tok.bodyStyle('sm', color: tok.textMuted),
                    ),
                  ),
                )
          else
            ...entries.map(
              (e) => Padding(
                padding: EdgeInsets.only(bottom: tok.space('snug')),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        _stars(e['stars'] is num ? e['stars'] as num : 0),
                        SizedBox(width: tok.space('tight')),
                        Expanded(
                          child: Text(
                            '${e['name'] ?? 'Guest'} · ${_relTimeCompact(e['created_at'])}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tok.bodyStyle('xs', color: tok.textMuted),
                          ),
                        ),
                        if (e['id'] != null && isOwner && onDelete != null)
                          InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => onDelete!('${e['id']}'),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                Icons.close,
                                size: 14,
                                color: tok.textMuted,
                              ),
                            ),
                          )
                        else if (e['id'] != null &&
                            !isOwner &&
                            onReport != null)
                          InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => onReport!('${e['id']}'),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                Icons.flag_outlined,
                                size: 13,
                                color: tok.textMuted,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: tok.space('xtight')),
                    Text(
                      (e['text'] ?? '').toString(),
                      style: tok.bodyStyle('sm'),
                    ),
                  ],
                ),
              ),
            ),
          if (!isHost) ...[
            SizedBox(height: tok.space('tight')),
            FilledButton.tonal(
              onPressed: () => _openComposer(context),
              child: Text(ctaLabel.isEmpty ? 'Leave a review' : ctaLabel),
            ),
          ],
        ],
      ),
    );
  }
}

/// The review composer: star picker + text, submit disabled until both are
/// present (the server re-validates both regardless).
class _ReviewComposerDialog extends StatefulWidget {
  final DesignTokens tok;
  final void Function(int stars, String text) onSubmit;

  const _ReviewComposerDialog({required this.tok, required this.onSubmit});

  @override
  State<_ReviewComposerDialog> createState() => _ReviewComposerDialogState();
}

class _ReviewComposerDialogState extends State<_ReviewComposerDialog> {
  final TextEditingController _draft = TextEditingController();
  int _stars = 0;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final ready = _stars > 0 && _draft.text.trim().isNotEmpty;
    return AlertDialog(
      backgroundColor: tok.surface,
      surfaceTintColor: Colors.transparent,
      title: Text('Leave a review', style: tok.headingStyle('h3')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Walk Oct 10 2026: each star says what it gives to a screen
              // reader – five unnamed buttons were one star five times.
              for (var i = 1; i <= 5; i++)
                Semantics(
                  button: true,
                  selected: i <= _stars,
                  label: i == 1 ? '1 star' : '$i stars',
                  onTap: () => setState(() => _stars = i),
                  excludeSemantics: true,
                  child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() => _stars = i),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      i <= _stars ? Icons.star : Icons.star_border,
                      size: 28,
                      color: tok.toneInk('warning'),
                    ),
                  ),
                  ),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
          SizedBox(
            width: 360,
            child: TextField(
              controller: _draft,
              maxLength: 1000,
              maxLines: 4,
              minLines: 2,
              style: tok.bodyStyle('sm'),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'How was it?',
                counterText: '',
                filled: true,
                fillColor: tok.surfaceInset,
                border: OutlineInputBorder(borderRadius: tok.brFor('card')),
                isDense: true,
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          style: eventPanelLinkStyle(tok),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: eventPanelPrimaryStyle(tok),
          onPressed: ready
              ? () {
                  Navigator.of(context).pop();
                  widget.onSubmit(_stars, _draft.text.trim());
                }
              : null,
          child: const Text('Submit'),
        ),
      ],
    );
  }
}
