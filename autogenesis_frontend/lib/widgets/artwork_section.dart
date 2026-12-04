// VISUAL-PLAN — the ARTWORK controls, inside the App theme sheet.
//
// This is the sheet where a host already changes how the event looks, and the
// artwork is part of that, so it lives here rather than on a surface of its
// own. It offers five things, deliberately in cost order, because only the
// last one spends a model call:
//
//   1. HOW LOUD  quiet, bold or none (EVENT-IMAGE-PLAN §3). The same artwork
//                at a different size — the platform used to decide this once
//                for every event, which was right for a rota and wrong for a
//                birthday.
//   2. LOOKS     swap to one of the alternates the original generation already
//                returned. Free, instant, and reversible — the look being
//                replaced goes back into the pool.
//   3. COLORS    a well per color the artwork actually paints with. This is
//                what the palette slots are for: a host nudges the rainbow
//                themselves instead of regenerating and hoping.
//   4. THE WORD  the short string drawn OVER the artwork (§1). Not an edit to
//                the drawing — the drawing holds no text at all — which is
//                exactly why it costs nothing and survives a swap.
//   5. NEW       describe what they want and get new artwork. One call, queued,
//                and the event keeps what it has until the new one lands.
//                Offered in the theme sheet only (`offerNewArtwork`).
//
// Drawn in the order people use it (looks, how loud, words, colours), not the
// cost order above. Shareables no longer embeds this; it opens it as a page.
//
// Owner-only — the server gates every one of these on ownership too; this only
// decides whether to draw the controls.

import 'dart:async';

import 'package:flutter/material.dart';

import '../renderer/ast_renderer.dart' show astOpeningBanner;
import '../renderer/design_tokens.dart';
import '../renderer/part_looks.dart' show kCoverLayouts, kCoverSizes;
import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import 'cover_framer.dart';
import 'event_panel.dart';
import 'motif_background.dart';
import 'picture_picker.dart';
import 'wheel_color_picker.dart';
import 'photo_colour.dart';
import 'mimi_ui.dart';

class ArtworkSection extends StatefulWidget {
  const ArtworkSection({
    super.key,
    required this.svc,
    required this.tokens,
    this.onPickPhoto,
    this.offerNewArtwork = false,
    this.compact = false,
    this.offerPhotoColour = false,
    this.pageState,
  });

  /// The state the event page is drawn with, so the opening banner found for
  /// its cover settings is the one on screen ([astOpeningBanner]); the
  /// channel's own state when not given.
  final Map<String, dynamic>? pageState;

  /// EVENT-PAGE-PLAN §2: offer the host's picture's colour as the event's
  /// accent. Only where the look can be changed (the theme sheet and the
  /// setup dock, both of which stage theme changes); Shareables leaves it off.
  final bool offerPhotoColour;

  final BuildChannelService svc;

  /// THE SETUP DOCK'S CUT (ONE-PASS-PLAN, the client half): the looks and the
  /// host's own picture, and nothing else. The dock is the first moment after
  /// a build lands and it has two other jobs in it, so the controls a host
  /// GOES LOOKING for — how loud, the word over the artwork, the colour wells,
  /// "make new artwork" — stay in the theme sheet, which is the door they go
  /// looking through. These two are the ones the guard needs them to SEE.
  ///
  /// A mode on this widget rather than a second one beside it: a second copy
  /// of the tiles is exactly the drift this codebase keeps paying for, and
  /// there were already two (this and the wait screen's).
  final bool compact;

  /// Whether "Make new artwork" is offered. Only the THEME SHEET turns it on —
  /// it is the owner's editor for how the event looks, and the one place a
  /// model call to redraw the artwork belongs. Shareables opens this section
  /// without it.
  final bool offerNewArtwork;

  /// Opens the host screen's existing upload flow and returns the hosted URL,
  /// or null if they backed out. Passed in rather than reimplemented: it is the
  /// same picker every other image in the product goes through.
  final Future<String?> Function()? onPickPhoto;

  /// The tokens the EVENT is currently rendered with, so a preview shows what
  /// the artwork would actually look like on this page rather than in some
  /// neutral swatch.
  final DesignTokens tokens;

  @override
  State<ArtworkSection> createState() => _ArtworkSectionState();
}

class _ArtworkSectionState extends State<ArtworkSection> {
  final _prompt = TextEditingController();

  // EVENT-IMAGE-PLAN §1 — the host's own word over their own artwork. Held in
  // a controller with the value it was seeded from, so a display that changes
  // underneath (a swap, a regeneration landing) refreshes the field without
  // yanking the text out from under someone typing into it.
  final _display = TextEditingController();
  final _displayFocus = FocusNode();
  String _displaySeed = '';

  // EVENT-IMAGE-PLAN §4 — the second door to a picture: name a thing and the
  // platform resolves its real cover. `_kind` is what they are naming, because
  // "Moonrise Kingdom" is a different lookup depending on the answer.
  final _find = TextEditingController();
  String _kind = 'photo';
  bool _photoPane = false;

  List<Map<String, dynamic>> _options = const [];
  bool _loading = true;
  bool _busy = false;

  // The strip is read again when a drawing lands or fails
  // (`BuildChannelService.motifStripVersion`).
  int _stripSeen = 0;

  @override
  void initState() {
    super.initState();
    _stripSeen = widget.svc.motifStripVersion;
    _seedDisplay();
    _loadOptions();
  }

  @override
  void dispose() {
    // Closing the page inside the autosave pause must not lose the words.
    // Fired, not awaited: the service outlives this widget.
    if (_displayTimer?.isActive ?? false) {
      final text = _display.text.trim();
      if (text != _displaySeed) widget.svc.setMotifDisplay(text);
    }
    _displayTimer?.cancel();
    _prompt.dispose();
    _display.dispose();
    _displayFocus.dispose();
    _find.dispose();
    super.dispose();
  }

  String _displayTextOf(Map? motif) {
    final d = motif == null ? null : motif['display'];
    return d is Map ? '${d['text'] ?? ''}' : '';
  }

  void _seedDisplay() {
    final text = _displayTextOf(widget.svc.motif);
    _displaySeed = text;
    _display.text = text;
  }

  // Called from build. Re-seeds only when the server's answer has actually
  // changed AND the host is not in the middle of typing.
  //
  // The write itself is deferred to after the frame: setting a controller's
  // text notifies its listeners, and doing that during a build is how you get
  // "markNeedsBuild called during build". The seed is recorded synchronously so
  // the next build does not queue the same write again.
  void _syncDisplay(Map? motif) {
    final text = _displayTextOf(motif);
    if (text == _displaySeed || _displayFocus.hasFocus) return;

    _displaySeed = text;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_displayFocus.hasFocus) _display.text = text;
    });
  }

  // Called from build: a drawing landed in the strip (or did not come) since
  // it was read, so read it again – after the frame, never during it.
  void _syncStrip() {
    final v = widget.svc.motifStripVersion;
    if (v == _stripSeen) return;
    _stripSeen = v;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadOptions();
    });
  }

  Future<void> _loadOptions() async {
    final options = await widget.svc.listMotifOptions();
    if (!mounted) return;
    setState(() {
      _options = options;
      _loading = false;
    });
  }

  // UX-AUDIT-11 H1 (owner, Sep 24 2026): outside edit mode a change to the
  // artwork waits in the host's edits and the event on screen stays live, so
  // the line says where it went. The cover picture is the one change that is
  // live at once.
  static const _kWaitingLine = 'Waiting in your edits – guests see it once you save.';

  void _say(String? error, String ok) {
    if (!mounted) return;
    final text = error ?? (widget.svc.lastWriteWaiting ? _kWaitingLine : ok);
    if (text.isEmpty) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error == null ? null : Colors.red,
      ),
    );
  }

  Future<void> _pick(String id) async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.svc.pickMotif(id);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Artwork changed.');
    // The pool changed either way: the old look went back into it.
    if (error == null) _loadOptions();
  }

  // THE HOST'S FIVE (owner, Sep 25 2026): a saved drawing out of the strip,
  // to make room. It was paid for and cannot be made again, so it asks first.
  Future<void> _dismiss(String id) async {
    if (_busy) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remove this drawing?'),
        content: const Text("It leaves your saved drawings and can't be brought back."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    final error = await widget.svc.dismissMotif(id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) _say(error, '');
    _loadOptions();
  }

  Future<void> _setVariant(String variant) async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.svc.setMotifVariant(variant);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Look changed.');
  }

  Future<void> _setCoverHeight(String height) async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.svc.setCoverHeight(height);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, '');
  }

  // COVER HEIGHT (owner, Sep 22 2026): how tall the host's own photo is drawn.
  // Named steps, because a height in pixels is right on one screen only. The
  // line under them is the one rule a host would otherwise meet as a surprise:
  // on a short screen the picture gives way before the answer buttons do.
  Widget _photoHeight(String? cover, String now, ColorScheme cs) {
    if (cover == null || cover.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // "Shape" since Auto and Square (Sep 28 2026): a square is not a height.
          Text(
            'Shape',
            style: TextStyle(
              fontSize: MimiType.caption,
              fontWeight: FontWeight.w700,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          // Three short answers: the one switch (pattern 3, UX-AUDIT-13 X2) –
          // it was a chip each.
          EventPanelChoice<String>(
            question: 'Shape',
            value: now,
            tokens: widget.tokens,
            options: const [
              // THE PHOTO'S OWN SHAPE (owner, Sep 28 2026): the step nearest
              // the picture's proportions – the answer until the host picks.
              PanelOption('auto', 'Auto', key: ValueKey('cover-height-auto')),
              PanelOption('short', 'Short', key: ValueKey('cover-height-short')),
              PanelOption('medium', 'Medium', key: ValueKey('cover-height-medium')),
              PanelOption('tall', 'Tall', key: ValueKey('cover-height-tall')),
              // MEDIA-AUDIT V3: a portrait photo kept whole; beside the
              // title on a wide screen.
              PanelOption('square', 'Square', key: ValueKey('cover-height-square')),
            ],
            onChanged: _busy ? null : _setCoverHeight,
          ),
          const SizedBox(height: 6),
          Text(
            // One shape everywhere (owner, Sep 27 2026) – it no longer gives
            // way on a small screen.
            'Auto keeps the photo as close to its own shape as it can. Whichever '
            'you pick, it shows this shape everywhere – the event, your home and '
            'the opening screen.',
            style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  // THE OPENING BANNER'S PICTURE (COVER-PLAN §4, owner Sep 29 2026): where
  // it goes against the banner's words and how big it is – the banner's own
  // two settings (its sheet has them too), written to it through the same
  // style door and staged like every edit to the page. Nothing when the page
  // does not open on a banner.
  Widget _bannerPlacement(ColorScheme cs) {
    final svc = widget.svc;
    final banner = astOpeningBanner(svc.ast, widget.pageState ?? svc.state);
    if (banner == null) return const SizedBox.shrink();
    final layout = '${banner.node['cover_layout'] ?? ''}';
    final size = '${banner.node['cover_size'] ?? ''}';

    void write(String key, String value, String event, String prop) {
      svc.draftNodeOp('set_style', banner.path, 'Band', {key: value, 'nid': '${banner.node['nid'] ?? ''}'});
      FunnelClient.instance.track(event, buildId: svc.buildId, props: {prop: value, 'door': 'edit_mode'});
    }

    String keyOf(String v) => v.isEmpty ? 'auto' : v;

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // EVERY ROW SAYS WHAT IT SETS (walk, Journey 11): three rows read
          // "Auto", two of them with nothing to say what they were for – a
          // value row is the answer, so its question stands over it, as
          // "Shape" does.
          _rowCaption('Where it goes', cs),
          EventPanelChoice<String>(
            rowKey: const ValueKey('cover-layout'),
            question: 'Where it goes',
            value: layout,
            tokens: widget.tokens,
            options: [
              for (final (v, words) in kCoverLayouts) PanelOption(v, words, key: ValueKey('cover-layout-${keyOf(v)}')),
            ],
            onChanged: _busy ? null : (v) => write('cover_layout', v, 'banner_look_set', 'layout'),
          ),
          if (layout != 'none') ...[
            const SizedBox(height: 8),
            _rowCaption('Size', cs),
            EventPanelChoice<String>(
              rowKey: const ValueKey('cover-size'),
              question: 'Size',
              value: size,
              tokens: widget.tokens,
              options: [
                for (final (v, words) in kCoverSizes) PanelOption(v, words, key: ValueKey('cover-size-${keyOf(v)}')),
              ],
              onChanged: _busy ? null : (v) => write('cover_size', v, 'cover_size_set', 'size'),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Auto fits every screen. A smaller photo keeps its shape, and on a device a picture beside the words goes on top.',
            style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _rowCaption(String words, ColorScheme cs) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          words,
          style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
        ),
      );

  // THE PHOTO'S FRAME (owner, Sep 27 2026): the photo at the event's own
  // shape, dragged to choose what stays in it (`CoverFramer`).
  Widget _photoFrame(String? cover, Map? art, ColorScheme cs) {
    if (cover == null || cover.isEmpty) return const SizedBox.shrink();
    final rawAspect = art?['cover_aspect'];
    final aspect = rawAspect is num && rawAspect > 0 ? rawAspect.toDouble() : 2.0;

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Frame',
            style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          CoverFramer(
            url: cover,
            aspect: aspect,
            focus: art?['cover_focus'] is Map ? art!['cover_focus'] as Map : null,
            by: art?['cover_focus_by'] as String?,
            enabled: !_busy,
            // Tinted as the event shows it (COVER-PLAN §5).
            tint: coverTintFor(
              widget.svc.ast?['theme'] is Map ? widget.svc.ast!['theme'] as Map : null,
              fallbackAccent: widget.tokens.accent,
            ),
            onSave: (x, y, zoom) async {
              final error = await widget.svc.setCoverFocus(x, y, zoom: zoom);
              if (mounted) _say(error, '');
            },
            onAuto: () async {
              final error = await widget.svc.setCoverFocusAuto();
              if (mounted) _say(error, 'Mimi will frame it.');
            },
          ),
        ],
      ),
    );
  }

  // COVER-PLAN §5 (owner, Sep 28 2026): the photo in the event's own colours,
  // and a slow drift over it. Both are the page's theme, so they stage like
  // the rest of the look and show on the event at once.
  Widget _photoTreatment(String? cover, ColorScheme cs) {
    if (cover == null || cover.isEmpty) return const SizedBox.shrink();
    final theme = widget.svc.ast?['theme'] is Map ? widget.svc.ast!['theme'] as Map : const {};
    final rawTint = theme['cover_tint'];
    final tint = rawTint is num ? rawTint.toDouble().clamp(0.0, 1.0) : 0.0;
    final tinted = tint > 0;
    final moving = theme['cover_motion'] == 'on';
    final still = theme['motion'] == 'off';

    Widget toggle(String label, String? note, bool on, ValueChanged<bool>? onChanged, Key key) => Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontSize: MimiType.body, color: cs.onSurface)),
                  if (note != null)
                    Text(note, style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            MimiToggle(key: key, value: on, onChanged: _busy ? null : onChanged, tokens: widget.tokens),
          ],
        );

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          toggle(
            "Tint with the event's colours",
            'Any photo in your event\'s own colours.',
            tinted,
            (on) {
              widget.svc.draftTheme({'cover_tint': on ? 0.8 : ''});
              FunnelClient.instance.track('cover_tint_set', buildId: widget.svc.buildId, props: {'strength': on ? 0.8 : 0});
            },
            const ValueKey('cover-tint'),
          ),
          if (tinted)
            _TintStrength(
              value: tint,
              onDone: (v) {
                widget.svc.draftTheme({'cover_tint': double.parse(v.toStringAsFixed(2))});
                FunnelClient.instance.track('cover_tint_set', buildId: widget.svc.buildId, props: {'strength': v});
              },
            ),
          toggle(
            'Moving cover',
            still ? 'The page is set to Still, so it will not move.' : 'A slow drift over the photo.',
            moving,
            (on) {
              widget.svc.draftTheme({'cover_motion': on ? 'on' : 'off'});
              FunnelClient.instance.track('cover_motion_set', buildId: widget.svc.buildId, props: {'on': on});
            },
            const ValueKey('cover-motion'),
          ),
        ],
      ),
    );
  }

  Future<void> _uploadPhoto() async {
    final pick = widget.onPickPhoto;
    if (_busy || pick == null) return;

    final url = await pick();
    if (url == null || url.isEmpty || !mounted) return;

    setState(() => _busy = true);
    final error = await widget.svc.setCoverImage(url: url);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Photo added.');
  }

  // CREATE-PLAN §16 — the picture picker (search, mood chips, Photos · GIFs ·
  // Named, a grid). Its Upload hands back to this section's own upload flow,
  // the one every image in the product goes through.
  Future<void> _openPicker(String door) async {
    if (_busy) return;
    final result = await showPicturePicker(
      context,
      svc: widget.svc,
      door: door,
      canUpload: widget.onPickPhoto != null,
    );
    if (!mounted) return;
    switch (result) {
      case PicturePickerResult.picked:
        setState(() => _photoPane = false);
        _say(null, 'Picture added.');
      case PicturePickerResult.upload:
        await _uploadPhoto();
      case null:
        break;
    }
  }

  // CREATE-PLAN §16: the one-shot "name something" row is HIDDEN, not deleted —
  // the picker's Named tab is the same lookup with a result you can see before
  // it goes on the event. Flip this to bring the inline row back.
  static const bool _kInlineNamedSearch = false;

  Future<void> _findPhoto() async {
    if (_busy) return;
    final query = _find.text.trim();
    if (query.isEmpty) return;

    setState(() => _busy = true);
    final error = await widget.svc.setCoverImage(query: query, kind: _kind);
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Found it.');
    if (error == null) _find.clear();
  }

  Future<void> _removePhoto() async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.svc.setCoverImage(url: '');
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Photo removed.');
  }

  // Autosaved, so it keeps its own in-flight flag rather than `_busy` (which
  // disables every other control on the section) and says nothing on success —
  // the words appearing on the tile ARE the confirmation. A save requested
  // while one is in flight runs once more after it, with whatever is typed by
  // then, so the last keystroke always lands.
  Timer? _displayTimer;
  bool _savingDisplay = false;
  bool _displayAgain = false;

  Future<void> _saveDisplay() async {
    _displayTimer?.cancel();
    final text = _display.text.trim();
    if (text == _displaySeed) return;
    if (_savingDisplay) {
      _displayAgain = true;
      return;
    }

    setState(() => _savingDisplay = true);
    final error = await widget.svc.setMotifDisplay(text);
    if (!mounted) return;
    setState(() {
      _savingDisplay = false;
      if (error == null) _displaySeed = text;
    });
    if (error != null) _say(error, '');
    if (_displayAgain) {
      _displayAgain = false;
      _saveDisplay();
    }
  }

  Future<void> _regenerate() async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.svc.regenerateMotif(
      prompt: _prompt.text.trim().isEmpty ? null : _prompt.text.trim(),
    );
    if (!mounted) return;
    setState(() => _busy = false);

    // Queued, not done — say so honestly rather than implying the artwork has
    // already changed. It arrives with the next build payload.
    _say(
      error,
      widget.svc.editSession
          ? 'Making new artwork – it will appear here shortly.'
          : 'Making new artwork – it will wait in your edits.',
    );
    if (error == null) _prompt.clear();
  }

  Future<void> _editColor(String slot, String hex) async {
    final picked = await showWheelColorPicker(
      context,
      initial: _colorOf(hex),
    );
    if (picked == null || !mounted) return;

    final value =
        '#${(picked.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    setState(() => _busy = true);
    final error = await widget.svc.setMotifPalette({slot: value});
    if (!mounted) return;
    setState(() => _busy = false);
    _say(error, 'Colour updated.');
  }

  static Color _colorOf(String hex) {
    final v = hex.replaceFirst('#', '');
    final n = int.tryParse(v, radix: 16);
    return n == null ? Colors.grey : Color(0xFF000000 | n);
  }

  /// The slots the artwork actually paints with, in slot order. A declared
  /// colour the artwork never references would be a control that changes
  /// nothing, so it does not get a well.
  List<String> _liveSlots(Map<String, dynamic> motif) {
    final palette = motif['palette'];
    if (palette is! Map || palette.isEmpty) return const [];

    final svg = '${motif['background'] ?? ''}${motif['hero'] ?? ''}';
    final used = <String>{};
    for (final match in RegExp(r'(?:fill|stroke|stop-color)="(p\d)"').allMatches(svg)) {
      used.add(match.group(1)!);
    }

    final slots = palette.keys.map((k) => '$k').where(used.contains).toList()
      ..sort();
    return slots;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final motif = widget.svc.motif;
    // An event set to "none" still HAS artwork – it is put away, not gone, and
    // the server keeps sending it so this section has something to switch back
    // from. So the test is whether a motif exists at all, not whether a surface
    // came back drawn.
    final hasArtwork = motif != null && motif['id'] is String;
    final art = widget.svc.artwork;
    final variant = '${art?['variant'] ?? 'ground'}';
    final cover = art?['cover_image'] is String ? '${art!['cover_image']}' : null;
    final photo = variant == 'photo' || _photoPane;
    if (hasArtwork) _syncDisplay(motif);
    _syncStrip();
    final drawn = hasArtwork && !photo && variant != 'none';

    if (widget.compact) return _compact(motif, cover, photo, hasArtwork, cs);

    // IN THE ORDER PEOPLE USE IT: pick a picture, say how loud, put words on
    // it, then the colours. The explanatory paragraphs that sat over each
    // control are gone — one of them ("changes with the presets above") was
    // wrong wherever this section is not under the theme presets.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!photo && (!hasArtwork || variant != 'none')) ...[
          _looksStrip(hasArtwork ? motif : null, cs),
          const SizedBox(height: 12),
        ],

        _variantRow(photo ? 'photo' : variant, cs, hasArtwork),
        const SizedBox(height: 12),

        if (photo) ...[
          // Only before there is a picture: once there is one, the line
          // beside its thumbnail says the same thing (walk, Sep 22 2026).
          if (cover == null || cover.isEmpty) ...[
            Text(
              'A picture at the top of the page and on the card people '
              'see when you share the link.',
              style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
          ],
          _photoDoors(cover, cs),
          _photoHeight(cover, '${art?['cover_height'] ?? 'auto'}', cs),
          if (cover != null && cover.isNotEmpty) _bannerPlacement(cs),
          _photoFrame(cover, art, cs),
          _photoTreatment(cover, cs),
          _photoColour(cover),
        ],

        if (drawn) ...[
          _bannerPlacement(cs),
          const SizedBox(height: 4),
          _displayField(cs),
          _displayStyle(motif, cs),
          const SizedBox(height: 16),
          _colorWells(motif, cs),
        ],

        // "MAKE NEW ARTWORK" lives in the theme sheet only (the owner's
        // call, Sep 12 2026) — see [ArtworkSection.offerNewArtwork].
        if (widget.offerNewArtwork && !photo) ...[
          const SizedBox(height: 16),
          _newArtwork(cs),
        ],
      ],
    );
  }

  // ── the dock's cut ───────────────────────────────────────────────────────

  // Two things: what the artwork IS (the tiles, the current one first and
  // marked "On now"), and the other door (the host's own picture). A Wrap
  // rather than a Row — at 3.1x text the two buttons together are wider than
  // a phone.
  Widget _compact(
    Map<String, dynamic>? motif,
    String? cover,
    bool photo,
    bool hasArtwork,
    ColorScheme cs,
  ) {
    final hasCover = cover != null && cover.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A page already wearing the host's own photo has nothing to choose
        // between: the tiles would be offering to throw that photo away
        // without saying so.
        if (!photo) ...[
          _looksStrip(hasArtwork ? motif : null, cs),
          const SizedBox(height: 8),
        ],
        Wrap(
          spacing: 8,
          children: [
            if (widget.onPickPhoto != null)
              TextButton.icon(
                onPressed: _busy ? null : _uploadPhoto,
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                label: Text(
                  hasCover ? 'Use a different picture' : 'Use your own picture',
                ),
              ),
            TextButton.icon(
              onPressed: _busy ? null : () => _openPicker('make_it_yours'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              icon: const Icon(Icons.image_search_outlined, size: 16),
              label: const Text('Find a picture'),
            ),
            if (hasCover)
              TextButton(
                onPressed: _busy ? null : _removePhoto,
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                child: const Text('Remove it'),
              ),
          ],
        ),
        if (photo) _photoColour(cover),
      ],
    );
  }

  // EVENT-PAGE-PLAN §2: the picture's own colour, one tap from being the
  // event's accent. Nothing at all when there is no picture or no colour in it.
  Widget _photoColour(String? cover) {
    if (!widget.offerPhotoColour || cover == null || cover.isEmpty) return const SizedBox.shrink();
    final theme = widget.svc.ast?['theme'];
    final accent = theme is Map ? theme['accent']?.toString() : null;
    return PhotoColourOffer(
      url: cover,
      currentAccent: accent,
      buildId: widget.svc.buildId,
      onUse: (hex) => widget.svc.draftTheme({'accent': hex}),
    );
  }

  // ── how loud ─────────────────────────────────────────────────────────────

  // EVENT-IMAGE-PLAN §3. The platform used to make this decision once, for
  // every event, and it made it quietly – which is right for a chore rota and
  // wrong for a birthday. It is free either way: the same artwork, drawn at a
  // different size.
  static const _variants = [
    ('ground', 'Quiet', 'A texture behind the event'),
    ('subject', 'Bold', 'The artwork at the top of the page'),
    ('photo', 'Photo', 'A picture at the top'),
    ('none', 'None', 'Nothing at the top'),
  ];

  Widget _variantRow(String current, ColorScheme cs, bool hasArtwork) {
    // ONE QUESTION, FOUR ANSWERS: a value row showing the one in force with
    // what it means, opening the list (pattern 3, UX-AUDIT-13 X2) – it was a
    // chip each with the meaning in a tooltip.
    return EventPanelChoice<String>(
      rowKey: const ValueKey('artwork-variant'),
      question: 'At the top of the page',
      value: current,
      tokens: widget.tokens,
      options: [
        for (final (id, label, hint) in _variants)
          // Nothing to be quiet or bold ABOUT until this event has artwork –
          // but a photo needs none of it, so that answer stands on its own.
          if (hasArtwork || id == 'photo' || id == 'none')
            PanelOption(id, label, meaning: hint, key: ValueKey('artwork-variant-$id')),
      ],
      // Picking the one in force still opens its doors (a photo's).
      onChanged: _busy ? null : (id) => _chooseVariant(id, current),
    );
  }

  void _chooseVariant(String id, String current) {
    // "Photo" opens the doors rather than writing anything: an event with no
    // picture yet would land on a variant that falls straight back to the
    // artwork, and the chip would spring back under the host's finger. Setting
    // a picture is what chooses the look, server-side, in one round trip.
    if (id == 'photo') {
      setState(() => _photoPane = true);
      return;
    }

    setState(() => _photoPane = false);
    if (id != current) _setVariant(id);
  }

  // ── the host's own picture ───────────────────────────────────────────────

  Widget _photoDoors(String? cover, ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cover != null && cover.isNotEmpty) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  cover,
                  width: 116,
                  height: 74,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    width: 116,
                    height: 74,
                    color: cs.surfaceContainerHighest,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'On the page and on the card people see when you share '
                      'the link.',
                      style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: _busy ? null : _removePhoto,
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Take it off'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        // Doors are rows in a card (pattern 6) – they were outlined buttons.
        EventPanelCard(
          tokens: widget.tokens,
          children: [
            EventPanelRow(
              key: const ValueKey('artwork-find-picture'),
              tokens: widget.tokens,
              icon: Icons.image_search_outlined,
              title: 'Find a picture',
              subtitle: 'Photos, GIFs, an album or a film',
              onTap: _busy ? null : () => _openPicker('theme_sheet'),
            ),
            if (widget.onPickPhoto != null)
              EventPanelRow(
                key: const ValueKey('artwork-use-photo'),
                tokens: widget.tokens,
                icon: Icons.photo_outlined,
                title: cover == null ? 'Use a photo' : 'Use a different photo',
                subtitle: 'One of your own',
                onTap: _busy ? null : _uploadPhoto,
              ),
          ],
        ),

        if (_kInlineNamedSearch) ...[
        const SizedBox(height: 12),
        Text(
          'Or name something and Mimi will find the cover.',
          style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            DropdownButton<String>(
              value: _kind,
              isDense: true,
              style: TextStyle(fontSize: MimiType.body, color: cs.onSurface),
              underline: const SizedBox.shrink(),
              onChanged: _busy ? null : (v) => setState(() => _kind = v ?? 'photo'),
              items: const [
                DropdownMenuItem(value: 'photo', child: Text('Anything')),
                DropdownMenuItem(value: 'music', child: Text('Album')),
                DropdownMenuItem(value: 'movie', child: Text('Film')),
                DropdownMenuItem(value: 'tv', child: Text('Show')),
                DropdownMenuItem(value: 'book', child: Text('Book')),
                DropdownMenuItem(value: 'logo', child: Text('Logo')),
              ],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _find,
                enabled: !_busy,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _findPhoto(),
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  hintText: 'Name it',
                ),
                style: const TextStyle(fontSize: MimiType.body),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy ? null : _findPhoto,
              child: const Text('Find'),
            ),
          ],
        ),
        ],
      ],
    );
  }

  // ── the one word ─────────────────────────────────────────────────────────

  // The artwork itself contains no text – the server rejects any – so this is
  // not editing the drawing. It is a field the platform draws OVER the drawing,
  // which is why changing it costs nothing and keeps working after a swap.
  //
  // A LABEL, NOT A HINT THAT LOOKS LIKE A VALUE. The field used to carry
  // `hintText: '26'` at the same size and weight as typed text, with nothing
  // on screen that drew the saved words — so an empty field read as a filled
  // one, and a filled one gave no sign it had done anything. Now it is
  // labelled, the example is visibly an example, the words appear on the
  // "On now" tile, and it saves itself a moment after typing stops (a free,
  // reversible write, so there is nothing to confirm with an Apply button).
  Widget _displayField(ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Words on the artwork',
          style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: cs.onSurface),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _display,
          focusNode: _displayFocus,
          // NOT disabled while saving: a field that disables itself on an
          // autosave drops focus mid-word.
          // Autogenesis.Motif.Display.max_length/0. STILL ONE LINE to type
          // into: the server wraps to at most three, which is better than
          // asking somebody to place their own breaks in a field this size.
          maxLength: 42,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            _displayTimer?.cancel();
            _displayTimer = Timer(const Duration(milliseconds: 900), _saveDisplay);
          },
          onSubmitted: (_) => _saveDisplay(),
          onTapOutside: (_) {
            _displayFocus.unfocus();
            _saveDisplay();
          },
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            border: const OutlineInputBorder(),
            hintText: 'e.g. 26, an initial, a short line',
            hintStyle: TextStyle(fontSize: MimiType.rowLine, color: cs.outline, fontStyle: FontStyle.italic),
            suffixIcon: _savingDisplay
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : null,
          ),
          style: const TextStyle(fontSize: MimiType.body),
        ),
      ],
    );
  }

  // THE WORDS' SIZE, PLACE AND TILT (Journey 19: "Since 2019" was stamped
  // giant and slanted across the wave). Shown once there are words. Empty =
  // the artwork's own composition when it declared one, else a small straight
  // caption low on the drawing (`Motif.Display`).
  Widget _displayStyle(Map<String, dynamic>? motif, ColorScheme cs) {
    if (_display.text.trim().isEmpty) return const SizedBox.shrink();
    final style = motif?['display_style'] is Map ? Map<String, dynamic>.from(motif!['display_style'] as Map) : const <String, dynamic>{};
    String now(String k) => '${style[k] ?? ''}';

    Future<void> set(String part, String value) async {
      final error = await widget.svc.setMotifDisplayStyle({part: value});
      if (!mounted) return;
      _say(error, '');
    }

    Widget row(String part, String question, List<(String, String)> options) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _rowCaption(question, cs),
              EventPanelChoice<String>(
                rowKey: ValueKey('display-$part'),
                question: question,
                value: now(part),
                tokens: widget.tokens,
                options: [
                  for (final (v, words) in options) PanelOption(v, words, key: ValueKey('display-$part-${v.isEmpty ? 'auto' : v}')),
                ],
                onChanged: _busy ? null : (v) => set(part, v),
              ),
            ],
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row('size', 'Size', const [('', 'Auto'), ('s', 'Small'), ('m', 'Medium'), ('l', 'Large')]),
        row('place', 'Where they sit', const [('', 'Auto'), ('top', 'Top'), ('middle', 'Middle'), ('bottom', 'Bottom')]),
        row('tilt', 'Angle', const [('', 'Auto'), ('straight', 'Straight'), ('slanted', 'Slanted')]),
      ],
    );
  }

  // ── looks ────────────────────────────────────────────────────────────────

  /// `motif` is null for an event with no artwork yet: the strip is then only
  /// the choices, with no "On now" tile.
  Widget _looksStrip(Map<String, dynamic>? motif, ColorScheme cs) {
    if (_loading) {
      return const SizedBox(
        height: 84,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    if (motif == null && _options.isEmpty) {
      return Text(
        'No artwork to choose from right now.',
        style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
      );
    }

    return SizedBox(
      height: 84,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          if (motif != null)
            _tile(
              svg: motif['hero'] as String? ?? motif['background'] as String?,
              motif: motif,
              selected: true,
              label: 'On now',
              onTap: null,
              display: motif['display'] is Map ? motif['display'] as Map : null,
            ),
          for (final option in _options)
            _tile(
              svg: option['preview'] as String?,
              motif: option,
              selected: false,
              // The one guests see now, while the draft wears another.
              label: option['live'] == true ? 'Live now' : 'Try',
              onTap: option['id'] is String ? () => _pick(option['id'] as String) : null,
              onRemove: option['drawn'] == true && option['live'] != true && option['id'] is String
                  ? () => _dismiss(option['id'] as String)
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _tile({
    required String? svg,
    required Map? motif,
    required bool selected,
    required String label,
    required VoidCallback? onTap,
    Map? display,
    VoidCallback? onRemove,
  }) {
    final cs = Theme.of(context).colorScheme;
    final painted = MotifPaint.paint(svg, widget.tokens, motif: motif);

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        button: onTap != null,
        label: selected ? 'Current artwork' : 'Try this artwork',
        child: InkWell(
          onTap: _busy ? null : onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 132,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: widget.tokens.bg,
              border: Border.all(
                color: selected ? cs.onSurface : cs.outlineVariant,
                width: selected ? 2 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (painted != null)
                  MotifPreview(svg: painted)
                else
                  const SizedBox.shrink(),
                // The host's words, drawn the way the page draws them, so
                // typing into the field visibly changes something here.
                if (display != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: MotifDisplay(display: display, tokens: widget.tokens, motif: motif),
                    ),
                  ),
                Positioned(
                  left: 6,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.surface.withOpacity(0.86),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(fontSize: 10, color: cs.onSurface),
                    ),
                  ),
                ),
                // One of the host's saved drawings: removable, to make room.
                if (onRemove != null)
                  Positioned(
                    top: 2,
                    right: 2,
                    child: Material(
                      color: cs.surface.withValues(alpha: 0.86),
                      shape: const CircleBorder(),
                      child: IconButton(
                        tooltip: 'Remove this drawing',
                        onPressed: _busy ? null : onRemove,
                        icon: const Icon(Icons.close_rounded, size: 14),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 26, height: 26),
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── colors ───────────────────────────────────────────────────────────────

  Widget _colorWells(Map<String, dynamic> motif, ColorScheme cs) {
    final slots = _liveSlots(motif);
    if (slots.isEmpty) {
      // The ordinary case: artwork painted from the theme's own roles, which
      // the presets and the accent rows above already control. Offering empty
      // colour wells here would imply a knob that does not exist.
      return const SizedBox.shrink();
    }

    final palette = motif['palette'] as Map;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "This artwork has its own colours – they stay put when you change "
          'the theme.',
          style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Wrap(
          children: [
            for (final slot in slots)
              Padding(
                padding: const EdgeInsets.only(right: 8, bottom: 8),
                child: Tooltip(
                  message: 'Change this colour',
                  child: InkWell(
                    onTap: _busy ? null : () => _editColor(slot, '${palette[slot]}'),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _colorOf('${palette[slot]}'),
                        border: Border.all(color: cs.outlineVariant),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ── new artwork ──────────────────────────────────────────────────────────

  Widget _newArtwork(ColorScheme cs) {
    final svc = widget.svc;
    final full = svc.motifStripFull;
    final making = svc.motifMaking;
    final blocked = _busy || full || making;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // THE HOST'S FIVE (owner, Sep 25 2026): every drawing is kept, so the
        // count is what a new one costs – and a full strip asks for room
        // rather than dropping one.
        if (!_loading) Text(
          full
              ? '${svc.motifDrawn} of ${svc.motifDrawnMax} drawings saved – remove one to make a new drawing.'
              : '${svc.motifDrawn} of ${svc.motifDrawnMax} drawings saved. Each new drawing is kept here.',
          style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _prompt,
          enabled: !blocked,
          minLines: 1,
          maxLines: 2,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => blocked ? null : _regenerate(),
          decoration: InputDecoration(
            isDense: true,
            border: const OutlineInputBorder(),
            hintText: 'Describe a look – "rainbow confetti", "deep navy"',
            hintStyle: TextStyle(fontSize: MimiType.rowLine, color: cs.onSurfaceVariant),
          ),
          style: const TextStyle(fontSize: MimiType.body),
        ),
        const SizedBox(height: 8),
        // A WRAP, not a Row: at iOS's largest text the button alone is wider
        // than the Look sheet, and a Row gave it unbounded width to overflow
        // into (39px at 390 wide). Wrapped, its label wraps inside it.
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              onPressed: blocked ? null : _regenerate,
              icon: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome, size: 16),
              label: const Text('Make new artwork'),
            ),
            if (making)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Text(
                  'On its way – it appears when it lands.',
                  style: TextStyle(fontSize: MimiType.micro, color: cs.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// How strongly the cover takes the event's colours (COVER-PLAN §5): shown as
/// it is dragged, staged when the host lets go.
class _TintStrength extends StatefulWidget {
  const _TintStrength({required this.value, required this.onDone});

  final double value;
  final ValueChanged<double> onDone;

  @override
  State<_TintStrength> createState() => _TintStrengthState();
}

class _TintStrengthState extends State<_TintStrength> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text('A touch', style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant)),
        Expanded(
          child: Slider(
            key: const ValueKey('cover-tint-strength'),
            value: (_drag ?? widget.value).clamp(0.05, 1.0),
            min: 0.05,
            max: 1,
            semanticFormatterCallback: (v) => 'Tint ${(v * 100).round()}%',
            onChanged: (v) => setState(() => _drag = v),
            onChangeEnd: (v) {
              widget.onDone(v);
              setState(() => _drag = null);
            },
          ),
        ),
        Text('All the way', style: TextStyle(fontSize: MimiType.caption, color: cs.onSurfaceVariant)),
      ],
    );
  }
}
