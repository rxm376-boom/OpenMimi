part of '../ast_renderer.dart';

// Typography, media, indicators, row shaping and inline series.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _TextMediaBuilders on _RenderNode {

  // ==========================================================================
  // TYPOGRAPHY
  // ==========================================================================

  Widget _heading(BuildContext context) {
    final tok = t(context);
    final level = (_optInt(node['level']) ?? 2).clamp(1, 4);
    final displayLevel = node['display'] == true;
    final role = tok.headingRoleFor(level, display: displayLevel);
    final tone = node['tone'] as String?;
    final on = SurfaceScope.of(context);
    // OWNER TEXT COLOR: a Heading carrying its own Edit-Mode accent (and no
    // explicit tone) means "color these words" — text doesn't normally derive
    // from accent, so without this the picked hex would be invisible on a
    // plain title. The scoped accent IS the picked hex at this point.
    final ownColor = tone == null && _parseHexColor(node['accent']) != null;
    final color = ownColor ? tok.accentInk : tok.contentColor(tone, on);
    final content = StateResolver.resolveString(node['content'], state);
    final headStyle = tok.headingStyle(
      role,
      color: color,
      family: tok.resolveNodeFont(node['font'], display: true),
    );
    // RENDER-PLAN part 3: at iOS's 3.1x a heading's one long word was wider
    // than the phone and broke mid-word ("Friendsgiv / ing"). WordFit brings
    // the size down just enough for the word to stay whole. It measures the
    // heading's REAL width (part 4) — except inside a horizontal strip
    // (_IntrinsicScope), which asks for intrinsic sizes a LayoutBuilder
    // cannot answer; there it falls back to the screen less the page's and a
    // card's padding (rendered: a 48px gutter still broke the hero's word).
    final text = WordFit(
      text: content,
      style: headStyle,
      screenBound: _IntrinsicScope.of(context),
      gutter: 96,
      child: _maybeEditableText(
        context,
        display: content,
        align: Variants.textAlign(node['align'] as String?),
        style: headStyle,
      ),
    );
    // Metallic two-tone fill for HERO (display) headings on a neutral surface —
    // the "wordmark" look that reads as designed. Skipped on accent bands (text
    // is already onAccent), when a specific tone is requested, or via
    // "gradient": false. Off by default for non-display headings.
    // An explicitly picked color renders FLAT and exact — the two-tone
    // wordmark gradient would dilute it.
    final wantGradient =
        displayLevel &&
        !on &&
        tone == null &&
        !ownColor &&
        node['gradient'] != false;
    return Semantics(header: true, headingLevel: level, child: wantGradient ? _gradientText(tok, text) : text);
  }

  // Fill a text widget's glyphs with the brand two-tone gradient (accent →
  // secondary), each colour moved until it reads on the page (`inkGradient`).
  // Used for hero display type; srcIn paints only the opaque pixels.
  Widget _gradientText(DesignTokens tok, Widget child) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => tok.inkGradient.createShader(bounds),
      child: child,
    );
  }

  Widget _overline(BuildContext context) {
    final tok = t(context);
    final on = SurfaceScope.of(context);
    final tone = node['tone'] as String?;
    // Default overline color is the accent — but that vanishes on an accent
    // band, so on-accent surfaces use the contrasting on-accent color instead.
    final color = on
        ? tok.onAccent
        : (tone != null && tone != 'neutral' ? tok.toneText(tone) : tok.accentInk);
    return _maybeEditableText(
      context,
      display: StateResolver.resolveString(
        node['content'],
        state,
      ).toUpperCase(),
      align: Variants.textAlign(node['align'] as String?),
      style: tok.overlineStyle(
        node['size'] as String?,
        color: color,
        family: tok.resolveNodeFont(node['font'], display: true),
      ),
      expr: node['content'],
      slot: 'content',
    );
  }

  Widget _text(BuildContext context) {
    final tok = t(context);
    final tone = node['tone'] as String?;
    // Same owner-text-color rule as _heading: an Edit-Mode accent on a Text
    // node (no explicit tone) paints the words with the picked hex.
    final ownColor = tone == null && _parseHexColor(node['accent']) != null;
    final raw = node['content'];
    final display = StateResolver.resolveString(node['content'], state);
    // ORPHAN INTERPOLATION: a Text whose bindings all resolved EMPTY leaves
    // only its literal glue behind (a dash + an empty author binding renders as a
    // bare dash). If the template had bindings and what remains is nothing
    // but punctuation/whitespace, render nothing. Kept visible in Edit Mode
    // so the owner can still see and select the node.
    if (raw is String &&
        raw.contains(r'$') &&
        !EditScope.of(context) &&
        display
            .replaceAll(
              RegExp(
                '[\\s\\-\u2013\u2014\u2022\u00b7:|,.;()\\[\\]"\']',
              ),
              '',
            )
            .isEmpty) {
      return const SizedBox.shrink();
    }
    return _maybeEditableText(
      context,
      display: display,
      align: Variants.textAlign(node['align'] as String?),
      multiline: true,
      style: tok.bodyStyle(
        node['size'] as String?,
        weight: node['weight'] as String?,
        color: ownColor
            ? tok.accentInk
            : tok.contentColor(tone, SurfaceScope.of(context)),
        // display: false — a Text is body copy, so a pairing token here means
        // that pairing's BODY face, not its display face.
        family: tok.resolveNodeFont(node['font'], display: false),
      ),
    );
  }

  Widget _markdown(BuildContext context) {
    final tok = t(context);
    final data = StateResolver.resolveString(node['content'], state);
    final editingMarkdown =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['content']) != null;
    if (editingMarkdown) {
      return _maybeEditableText(
        context,
        display: data,
        multiline: true,
        style: tok.bodyStyle('md'),
        expr: node['content'],
        slot: 'content',
      );
    }

    return MarkdownBody(
      data: data,
      styleSheet: MarkdownStyleSheet(
        p: tok.bodyStyle('md'),
        h1: tok.headingStyle('h1'),
        h2: tok.headingStyle('h2'),
        h3: tok.headingStyle('h3'),
        listBullet: tok.bodyStyle('md'),
        strong: tok.bodyStyle('md', weight: 'bold'),
        a: tok.bodyStyle('md', color: tok.accentInk),
        blockquote: tok.bodyStyle('md', color: tok.textMuted),
        code: TextStyle(
          fontFamily: 'monospace',
          backgroundColor: tok.surfaceInset,
          color: tok.textStrong,
        ),
      ),
    );
  }

  // ==========================================================================
  // MEDIA
  // ==========================================================================

  Widget _image(BuildContext context) {
    final tok = t(context);
    final srcExpr = node['src'];
    // BRAND (owner, Sep 22 2026) — "src_dark" is the version of this picture
    // for a DARK page: a logo drawn for one background. A node that carries
    // the slot at all is saying "this picture cares which background it is
    // on", so when only the wrong version exists it is set on a plate rather
    // than left to vanish (a black wordmark on a dark page).
    final pick = _pickImageSource(tok, srcExpr);
    final src = pick.src;

    // THE HOST'S LOGO with no logo behind it yet. A guest sees nothing — an
    // empty logo is not a picture that failed. The owner sees the one thing
    // to do about it, like every other empty owner fact (`_ownerFillGate`,
    // which leaves this block to here), and the tap uploads straight into
    // their brand, so every event that shows their logo fills at once.
    if (src.isEmpty && _isOwnerLogoBinding(srcExpr)) {
      if (!StateResolver.resolveBool(r'$context.is_owner', state)) {
        return const SizedBox.shrink();
      }
      // Sized to its words, not to the logo's share of the column: a third
      // of a device column is too narrow to say "Add your logo" on one line.
      return Align(alignment: _imageAlignment(), child: _logoPromptTile(context));
    }

    final radius = Variants.imageRadius(tok, node['radius'] as String?);
    final fit = Variants.imageFit(node['fit'] as String?);
    final aspect = _parseAspect(node['aspect']);
    // A "seed" (or "alt") gives the empty/failed placeholder a stable, distinct
    // gradient + initials — set it to "$item.title" so every card differs.
    final seed = StateResolver.resolveString(
      node['seed'] ?? node['alt'],
      state,
    );

    // The owner can replace ANY image bound to a top-level $state key with their
    // own upload — the honest, always-accurate path (no stock-photo guessing).
    final editTarget = _imageEditTarget(context, srcExpr);

    // An empty image the OWNER can upload to shouldn't render the decorative
    // monogram — that reads as a finished photo and invites nothing. Show an
    // explicit "Add a photo" call-to-action (the whole tile taps to upload).
    final showUploadPrompt = src.isEmpty && editTarget != null;

    Widget body;
    if (src.isEmpty) {
      // Three states, not one: a fetched image still loading gets a clear
      // "working" indicator instead of the designed empty placeholder (which
      // reads as "done, nothing here" — the "did it break?" confusion).
      final fill = showUploadPrompt
          ? _imageUploadPromptFill(context, editTarget)
          : _imageFetchPending(srcExpr)
          ? _imageLoadingFill(seed, t(context))
          : _imagePlaceholderFill(seed, t(context));
      body = ClipRRect(
        borderRadius: radius,
        child: AspectRatio(aspectRatio: aspect ?? 16 / 9, child: fill),
      );
    } else {
      Widget img;
      if (aspect != null) {
        // Fixed aspect: fill the box with the requested fit (cover crops to fill).
        img = AspectRatio(
          aspectRatio: aspect,
          child: _netImage(
            src,
            fit: fit,
            placeholder: Container(color: tok.surfaceInset),
            error: _imagePlaceholderFill(seed, t(context)),
          ),
        );
      } else {
        // No fixed aspect → show the WHOLE image at its NATURAL ratio, scaled to
        // the available width (no crop, no letterbox).
        img = _netImage(
          src,
          width: double.infinity,
          fit: BoxFit.fitWidth,
          placeholder: AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(color: tok.surfaceInset),
          ),
          error: AspectRatio(
            aspectRatio: 16 / 9,
            child: _imagePlaceholderFill(seed, t(context)),
          ),
        );
      }
      body = ClipRRect(borderRadius: radius, child: img);
      if (pick.plate != null) body = _onPlate(tok, body, pick.plate!);
    }

    // UX-AUDIT-4 M6: WHAT A SCREEN READER SAYS FOR THE PICTURE. Every picture
    // on every page used to read as nothing (`alt` only seeded the
    // placeholder's colours). The words are DERIVED here, so the builder model
    // is taught nothing new (owner's ruling) – see [_pictureWords]. A picture
    // with no words anywhere near it is left out of the tree rather than
    // announced as a bare "image". The owner's upload prompt is a control,
    // not a picture, and keeps its own words.
    if (!showUploadPrompt) {
      final words = _pictureWords(context);
      body = words.isEmpty
          ? ExcludeSemantics(child: body)
          : Semantics(
              container: true,
              image: true,
              label: words,
              excludeSemantics: true,
              child: body,
            );
    }

    // The prompt IS the uploader (whole tile taps), so don't also stack the
    // corner camera button on it; that's only for replacing an existing photo.
    return _sizedImage(
      (editTarget != null && !showUploadPrompt)
          ? _withImageUpload(context, body, editTarget)
          : body,
    );
  }

  // ==========================================================================
  // PICTURE SIZE (owner, Sep 22 2026) — "width" is a SHARE of the column,
  // never pixels, so the same choice looks the same on a device and a laptop:
  // small a third, medium a half, large three quarters, absent the whole
  // column. "align" places a narrower picture. No LayoutBuilder: a picture
  // can sit inside a horizontal strip, which asks for intrinsic sizes a
  // LayoutBuilder cannot give, and an unbounded width simply passes through.
  // ==========================================================================

  static const _imageWidthShares = {'small': 1 / 3, 'medium': 0.5, 'large': 0.75};

  Widget _sizedImage(Widget child) {
    final share = _imageWidthShares['${node['width'] ?? ''}'];
    if (share == null) return child;
    return Align(
      alignment: _imageAlignment(),
      child: FractionallySizedBox(widthFactor: share, child: child),
    );
  }

  AlignmentGeometry _imageAlignment() => switch ('${node['align'] ?? ''}') {
    'center' => Alignment.center,
    'end' => AlignmentDirectional.centerEnd,
    _ => AlignmentDirectional.centerStart,
  };

  bool _isOwnerLogoBinding(dynamic expr) =>
      expr is String && expr.trim().startsWith(r'$profile.owner.logo');

  /// Which version of the picture to draw on this page, and the plate it
  /// needs when only the other version exists.
  ({String src, Color? plate}) _pickImageSource(DesignTokens tok, dynamic srcExpr) {
    final light = StateResolver.resolveString(srcExpr, state);
    if (!node.containsKey('src_dark')) return (src: light, plate: null);
    final dark = StateResolver.resolveString(node['src_dark'], state);
    if (tok.isDark) {
      if (dark.isNotEmpty) return (src: dark, plate: null);
      return (src: light, plate: light.isEmpty ? null : const Color(0xFFFFFFFF));
    }
    if (light.isNotEmpty) return (src: light, plate: null);
    return (src: dark, plate: dark.isEmpty ? null : const Color(0xFF17171C));
  }

  Widget _onPlate(DesignTokens tok, Widget child, Color plate) => DecoratedBox(
    decoration: BoxDecoration(
      color: plate,
      borderRadius: BorderRadius.circular(tok.radiusFor('control')),
    ),
    child: Padding(padding: const EdgeInsets.all(10), child: child),
  );

  Widget _logoPromptTile(BuildContext context) {
    final tok = t(context);
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#logoprompt',
      onTap: onAction == null ? null : () => onAction!.call('__brand_logo__', const {}),
      builder: (pressed, hovered) => DecoratedBox(
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: BorderRadius.circular(tok.radiusFor('control')),
          border: Border.all(
            color: tok.accent.withValues(alpha: hovered ? 0.60 : 0.35),
            width: 1.4,
          ),
        ),
        child: Semantics(
          button: true,
          label: 'Add your logo',
          excludeSemantics: true,
          // The node carries the tap itself (WALK-LOG journey 7).
          onTap: onAction == null ? null : () => onAction!.call('__brand_logo__', const {}),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tok.space('normal'),
              vertical: tok.space('normal'),
            ),
            child: _inlineRun(tok, [
              Icon(Icons.add_photo_alternate_outlined, size: 20, color: tok.accentInk),
              Text(
                'Add your logo',
                style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // PICTURE WORDS (UX-AUDIT-4 M6) — a screen reader's words for an Image,
  // derived, first answer wins:
  //   1. an explicit "alt" – a page that has one, or the host's own words from
  //      the edit sheet's "Describe this picture";
  //   2. "query" – the image search the picture was found by ("sourdough
  //      loaf"), which is what it was chosen to show;
  //   3. inside a list row – the row's title, name, caption or label;
  //   4. the words of the section it sits in – its title, else its heading,
  //      else its first line of text (provided by [_children] through
  //      [_PictureWords]);
  //   5. nothing – decoration, left out of the tree.
  // The event's cover (the title) and the drawn artwork (never) are decided
  // where they are drawn, not here.
  // ==========================================================================

  String _pictureWords(BuildContext context) {
    final alt = _plainWords(node['alt']);
    if (alt.isNotEmpty) return alt;

    // 1b. what the platform's AI read the picture as – the same look that
    // moderates it (owner, Sep 19 2026). It saw the picture; everything
    // below only guesses from what is near it.
    final described = MediaAlts.forUrl(StateResolver.resolveString(node['src'], state));
    if (described != null && described.isNotEmpty) return described;

    final query = _plainWords(node['query']);
    if (query.isNotEmpty) return query;

    final row = state[r'$item'];
    if (row is Map) {
      for (final k in const ['title', 'name', 'caption', 'label']) {
        final v = row[k];
        if (v is String && v.trim().isNotEmpty) return _clipWords(v);
      }
    }

    return _PictureWords.of(context);
  }

  /// This container's own words for the pictures inside it, or '' — then the
  /// enclosing container's words stand (see [_children]).
  String _pictureWordsHere() {
    for (final k in const ['title', 'heading']) {
      final v = _plainWords(node[k]);
      if (v.isNotEmpty) return v;
    }
    final kids = (node['children'] as List?)?.whereType<Map>().toList() ??
        const <Map>[];
    for (final kinds in const [
      ['Heading', 'Overline'],
      ['Text', 'Markdown'],
    ]) {
      for (final c in kids) {
        if (!kinds.contains(c['type'])) continue;
        final v = _plainWords(c['content']);
        if (v.isNotEmpty) return v;
      }
    }
    for (final c in kids) {
      final v = _plainWords(c['caption']);
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  String _plainWords(dynamic expr) {
    if (expr == null) return '';
    final s = StateResolver.resolveString(expr, state);
    return s.trim().isEmpty ? '' : _clipWords(s);
  }

  // One line, and short: a paragraph used as a picture's name is read whole,
  // and then read again as the paragraph.
  static String _clipWords(String s) {
    final one = s.replaceAll(RegExp(r'[*_#>`]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (one.length <= 120) return one;
    final cut = one.substring(0, 120);
    final space = cut.lastIndexOf(' ');
    return '${space > 60 ? cut.substring(0, space) : cut}…';
  }

  // A full-tile "Add a photo" call-to-action for an empty but owner-uploadable
  // image. Tapping anywhere runs the same upload as the corner replace button.
  Widget _imageUploadPromptFill(
    BuildContext context,
    Map<String, dynamic> target,
  ) {
    final tok = t(context);
    final uploading = ephemeral.get('$path#imgup', false) == true;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#imgprompt',
      onTap: (uploading || onPickFile == null)
          ? null
          : () => _replaceImage(context, target),
      builder: (pressed, hovered) => DecoratedBox(
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          border: Border.all(
            color: tok.accent.withOpacity(hovered ? 0.60 : 0.35),
            width: 1.4,
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              uploading
                  ? SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: tok.accent,
                      ),
                    )
                  : Icon(
                      Icons.add_a_photo_outlined,
                      size: 26,
                      color: tok.accentInk,
                    ),
              SizedBox(height: tok.space('tight')),
              Text(
                uploading ? 'Uploading…' : 'Add a photo',
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: tok.accentInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // If src binds to a TOP-LEVEL $state key ("$state.logo.url" or "$state.logo"),
  // return {key, leaf} so the owner can own-write a replacement. Only top-level
  // keys — that's what update_owner_field can persist; $item rows and deep paths
  // get no button (nothing to safely write back to).
  // Inline text editing: a Text/Heading bound to a TOP-LEVEL $state key OR to a
  // $item field inside an editable list row becomes tap-to-edit for the owner in
  // edit mode (durable owner-write). A subtle underline marks it editable the
  // whole time edit mode is on; Preview hides it.
  Widget _maybeEditableText(
    BuildContext context, {
    required String display,
    required TextStyle style,
    TextAlign? align,
    bool multiline = false,
    int? maxLines,
    TextOverflow? overflow,
    dynamic expr,
    String slot = '',
    String? styleProp,
  }) {
    final contentExpr = expr ?? node['content'];
    final on =
        EditScope.of(context) &&
        _hostViewer(state);
    if (!on) {
      return Text(
        display,
        textAlign: align,
        maxLines: maxLines,
        overflow: overflow,
        style: style,
      );
    }

    final stateKey = _stateOwnerKey(contentExpr);
    RowEditScope? row;
    String? rowField;
    if (stateKey == null && contentExpr is String) {
      row = RowEditScope.maybeOf(context);
      if (row != null) rowField = _rowFieldOf(contentExpr, row.iterator);
      // `_have`, `_names`, `_item` … are the platform's read, not the row's.
      if (rowField != null && rowField.startsWith('_')) rowField = null;
    }
    // THE BLOCK'S OWN WORDS (the host's option, Oct 10 2026): a title a
    // platform part draws from a literal prop – or its own default, when
    // the prop is absent – is the host's to retype here too, written back
    // as the block's prop through the one block writer (`set_style`). Only
    // where the block has an address (`jsonPath`), and never over a
    // binding.
    final propWords = stateKey == null &&
        rowField == null &&
        styleProp != null &&
        onNodeOp != null &&
        jsonPath != null &&
        (contentExpr == null || (contentExpr is String && !contentExpr.contains(r'$')));

    if (stateKey == null && rowField == null && !propWords) {
      return Text(
        display,
        textAlign: align,
        maxLines: maxLines,
        overflow: overflow,
        style: style,
      );
    }

    // Distinct edit flag per prop so a Section's title + eyebrow don't toggle each
    // other (they share one node path).
    final editKey = '$path#txtedit#$slot';

    void submit(String v) {
      ephemeral.set(editKey, false);
      if (stateKey != null) {
        onAction?.call('__owner_field_update__', {'key': stateKey, 'value': v});
      } else if (rowField != null) {
        _submitRowField(row!, rowField, v);
      } else {
        onNodeOp!('set_style', jsonPath!, '${node['type']}', {styleProp!: v.trim(), 'nid': '${node['nid'] ?? ''}'});
      }
    }

    final tok = t(context);
    if (ephemeral.get<bool>(editKey, false)) {
      return _InlineCellEditor(
        initial: display,
        style: style,
        multiline: multiline,
        textAlign: align ?? TextAlign.start,
        onSubmit: submit,
        onCancel: () => ephemeral.set(editKey, false),
      );
    }

    // Use _Pressable (MouseRegion + GestureDetector), NOT InkWell. InkWell's ink
    // effect reads its referenceBox.size on every hover-highlight update; when an
    // editable value sits inside a Wrap/Container (e.g. a Chip in a ChipGroup)
    // that read faults with box.dart's "size accessed beyond permitted parent
    // access" assertion, spamming on each mouse-move AND swallowing the tap so
    // the field can't be edited. _Pressable is the same ink-free affordance the
    // working EditInline path uses, so it hovers/taps cleanly everywhere.
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$editKey#press',
      onTap: () => ephemeral.set(editKey, true),
      builder: (pressed, hovered) => DecoratedBox(
        decoration: BoxDecoration(
          color: tok.accent.withOpacity(hovered ? 0.10 : 0.06),
          border: Border(
            bottom: BorderSide(color: tok.accent.withOpacity(0.55), width: 1.2),
          ),
        ),
        child: Text(
          display.isEmpty ? 'Tap to edit' : display,
          textAlign: align,
          maxLines: maxLines,
          overflow: overflow,
          style: display.isEmpty ? style.copyWith(color: tok.textFaint) : style,
        ),
      ),
    );
  }

  // The same for a part's view that draws its title in a style of its own
  // (a poll's poster is larger than its list): the view hands over its words
  // and style. Null outside edit mode, so the view draws its own Text.
  Widget Function(String text, TextStyle style)? _partTitleEdit(BuildContext context) {
    if (!EditScope.of(context) || !_hostViewer(state)) return null;
    return (text, style) => _maybeEditableText(
          context,
          display: text,
          style: style,
          expr: node['title'],
          slot: 'title',
          styleProp: 'title',
        );
  }

  // A part's own title, tap-to-edit for the host in edit mode (the block's
  // `prop`, or its own [fallback] words while the prop is absent); null
  // anywhere else, so the part draws its own heading as before.
  Widget? _partTitle(BuildContext context, String prop, String fallback, TextStyle style) {
    if (!EditScope.of(context) || !_hostViewer(state)) return null;
    final shown = StateResolver.resolveString(node[prop], state);
    return _maybeEditableText(
      context,
      display: shown.isEmpty ? fallback : shown,
      style: style,
      expr: node[prop],
      slot: prop,
      styleProp: prop,
    );
  }

  // Top-level $state key a value binds to ("$state.tagline" -> "tagline"), or null
  // for $item rows / literals / deep paths (which update_owner_field can't persist).
  String? _stateOwnerKey(dynamic expr) {
    if (expr is! String) return null;
    final m = RegExp(r'^\$state\.([A-Za-z0-9_]+)$').firstMatch(expr);
    return m?.group(1);
  }

  // "just now" / "5m" / "3h" / "2d" from an ISO timestamp — null when the
  // value isn't a parseable time. Backs the mood chip's freshness suffix.
  String? _relativeAgeLabel(String iso) {
    if (iso.isEmpty) return null;
    final t = DateTime.tryParse(iso);
    if (t == null) return null;
    final d = DateTime.now().difference(t.toLocal());
    if (d.isNegative || d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes}m';
    if (d.inHours < 24) return '${d.inHours}h';
    return '${d.inDays}d';
  }

  // The field a "$item.<field>" / "$<iterator>.<field>" binding points at, or null.
  String? _rowFieldOf(String expr, String iter) {
    for (final p in ['\$item.', '\$$iter.']) {
      if (expr.startsWith(p)) {
        final f = expr.substring(p.length);
        if (RegExp(r'^[A-Za-z0-9_]+$').hasMatch(f)) return f;
      }
    }
    return null;
  }

  // The image edit target: {mode:'state',key,leaf} for a $state image, or
  // {mode:'row',arrayKey,index,field} for a $item image in an editable row.
  Map<String, dynamic>? _imageEditTarget(
    BuildContext context,
    dynamic srcExpr,
  ) {
    if (!EditScope.of(context) || !_hostViewer(state)) {
      return null;
    }
    final st = _imageOwnerTarget(srcExpr);
    if (st != null) {
      return {'mode': 'state', 'key': st['key'], 'leaf': st['leaf']};
    }
    final row = RowEditScope.maybeOf(context);
    if (row != null && srcExpr is String) {
      final f = _rowFieldOf(srcExpr, row.iterator);
      if (f != null) {
        return {
          'mode': 'row',
          'arrayKey': row.arrayKey,
          'collection': row.collection,
          'index': row.index,
          'rowId': row.rowId,
          'field': f,
        };
      }
    }
    return null;
  }

  // Route a row-field edit to the right write path: a collection op (durable
  // record mutation + auto-refresh) or a baked-array owner-write.
  void _submitRowField(RowEditScope row, String field, dynamic value) {
    if (row.collection != null) {
      onAction?.call('__owner_collection_op__', {
        'op': 'set_field',
        'collection': row.collection,
        'id': row.rowId,
        'field': field,
        'value': value,
      });
    } else if (row.arrayKey != null) {
      if (row.byId) {
        _writeRowFieldById(row.arrayKey!, row.rowId, field, value);
      } else {
        _writeRowField(row.arrayKey!, row.index, field, value);
      }
    }
  }

  // Id-keyed twins of _writeRowField / _rowDelete, used when an editable list is
  // a FILTERED/SORTED derived VIEW of a source array: the view index doesn't map
  // to the source position, so match the row by its id against the source array
  // and owner-write the whole array back. A no-match is a safe no-op.
  void _writeRowFieldById(
    String arrayKey,
    String id,
    String field,
    dynamic value,
  ) {
    final arr = StateResolver.resolve('\$state.$arrayKey', state);
    if (arr is! List) return;
    final list = arr
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : e)
        .toList();
    for (final e in list) {
      if (e is Map && '${e['id']}' == id) {
        e['$field'] = value;
        break;
      }
    }
    onAction?.call('__owner_field_update__', {'key': arrayKey, 'value': list});
  }

  void _rowDeleteById(String arrayKey, String id) {
    final arr = StateResolver.resolve('\$state.$arrayKey', state);
    if (arr is! List) return;
    final list = arr.where((e) => !(e is Map && '${e['id']}' == id)).toList();
    if (list.length == arr.length) return; // nothing matched
    onAction?.call('__owner_field_update__', {'key': arrayKey, 'value': list});
  }

  // ---- $state-array row mutations (owner-written whole, per update_owner_field) ----
  String _newRowId() => 'r${DateTime.now().microsecondsSinceEpoch}';

  void _writeRowField(String arrayKey, int index, String field, dynamic value) {
    final arr = StateResolver.resolve('\$state.$arrayKey', state);
    if (arr is! List || index < 0 || index >= arr.length) return;
    final list = arr
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : e)
        .toList();
    if (list[index] is Map) (list[index] as Map)['$field'] = value;
    onAction?.call('__owner_field_update__', {'key': arrayKey, 'value': list});
  }

  void _rowDelete(String arrayKey, int index) {
    final arr = StateResolver.resolve('\$state.$arrayKey', state);
    if (arr is! List || index < 0 || index >= arr.length) return;
    final list = List<dynamic>.from(arr)..removeAt(index);
    onAction?.call('__owner_field_update__', {'key': arrayKey, 'value': list});
  }

  void _rowAdd(String arrayKey) {
    final arr = StateResolver.resolve('\$state.$arrayKey', state);
    final list = arr is List ? List<dynamic>.from(arr) : <dynamic>[];
    final newRow = <String, dynamic>{};
    if (list.isNotEmpty && list.first is Map) {
      // Match the existing row shape, blank values, fresh id.
      (list.first as Map).forEach((k, v) {
        newRow['$k'] = k == 'id' ? _newRowId() : '';
      });
    } else {
      newRow['id'] = _newRowId();
    }
    list.add(newRow);
    onAction?.call('__owner_field_update__', {'key': arrayKey, 'value': list});
  }

  // A small delete (✕) on an editable list row, and an "Add" button after it.
  Widget _withRowDelete(
    BuildContext context,
    DesignTokens tok,
    Widget child,
    VoidCallback onDelete,
  ) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          top: 2,
          right: 2,
          child: Material(
            color: tok.toneColor('danger'),
            shape: const CircleBorder(),
            elevation: 3,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onDelete,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.close, size: 14, color: tok.onTone('danger')),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _addRowButton(
    BuildContext context,
    DesignTokens tok,
    VoidCallback onAdd,
  ) {
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: onAdd,
        icon: const Icon(Icons.add, size: 18),
        label: const Text('Add'),
        style: OutlinedButton.styleFrom(
          foregroundColor: tok.accentInk,
          side: BorderSide(color: tok.accent.withOpacity(0.5)),
        ),
      ),
    );
  }

  // A blank record shaped like the list's existing rows (minus id + system
  // fields) — the value for a collection_insert / array append on "Add".
  Map<String, dynamic> _blankRecordFrom(List data) {
    final rec = <String, dynamic>{};
    if (data.isNotEmpty && data.first is Map) {
      (data.first as Map).forEach((k, v) {
        final key = '$k';
        if (key == 'id' || key == 'created_by' || key == 'created_at') return;
        rec[key] = '';
      });
    }
    return rec;
  }

  Map<String, String?>? _imageOwnerTarget(dynamic srcExpr) {
    if (srcExpr is! String) return null;
    final m = RegExp(
      r'^\$state\.([A-Za-z0-9_]+)(?:\.(url|src|image|photo))?$',
    ).firstMatch(srcExpr);
    if (m == null) return null;
    return {'key': m.group(1)!, 'leaf': m.group(2)};
  }

  // A fetched image whose data object hasn't landed yet (empty map / missing its
  // url key) is still LOADING; a present-but-empty url is a real "nothing found".
  bool _imageFetchPending(dynamic srcExpr) {
    final tgt = _imageOwnerTarget(srcExpr);
    final leaf = tgt?['leaf'];
    if (tgt == null || leaf == null) return false;
    final parent = StateResolver.resolve('\$state.${tgt['key']}', state);
    if (parent == null) return true;
    if (parent is Map) return !parent.containsKey(leaf);
    return false;
  }

  // Loading fill: the designed gradient + a spinner and label, so a fetch in
  // flight reads as "working", never as a finished empty state.
  Widget _imageLoadingFill(String seed, DesignTokens tok) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _imagePlaceholderFill(seed, tok),
        DecoratedBox(
          decoration: BoxDecoration(color: Colors.black.withOpacity(0.22)),
        ),
        const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: Colors.white,
                ),
              ),
              SizedBox(height: 8),
              Text(
                'Finding an image…',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Owner-only "replace with your own" overlay: a small camera button that
  // uploads a file and durably owner-writes its URL into the image's $state slot.
  Widget _withImageUpload(
    BuildContext context,
    Widget child,
    Map<String, dynamic> target,
  ) {
    final uploadingKey = '$path#imgup';
    final uploading = ephemeral.get(uploadingKey, false) == true;
    return Stack(
      children: [
        child,
        Positioned(
          right: 6,
          bottom: 6,
          child: Material(
            color: Colors.black.withOpacity(0.55),
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            // A camera glyph and nothing else: say what it does (M6).
            child: Semantics(
              button: true,
              label: uploading ? 'Uploading a photo' : 'Replace this photo',
              child: InkWell(
              onTap: (uploading || onPickFile == null)
                  ? null
                  : () => _replaceImage(context, target),
              child: Padding(
                padding: const EdgeInsets.all(7),
                child: uploading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.photo_camera_outlined,
                        size: 16,
                        color: Colors.white,
                      ),
              ),
            ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _replaceImage(BuildContext context, Map<String, dynamic> target) async {
    final pickPicture = PicturePickScope.of(context);
    if (onPickFile == null && pickPicture == null) return;
    final uploadingKey = '$path#imgup';
    ephemeral.set(uploadingKey, true);
    try {
      final url = pickPicture != null ? await pickPicture() : await onPickFile!('image');
      if (url == null || url.isEmpty) return;

      if (target['mode'] == 'row') {
        final coll = target['collection'];
        if (coll is String && coll.isNotEmpty) {
          onAction?.call('__owner_collection_op__', {
            'op': 'set_field',
            'collection': coll,
            'id': target['rowId'],
            'field': target['field'],
            'value': url,
          });
        } else {
          _writeRowField(
            target['arrayKey'] as String,
            target['index'] as int,
            target['field'] as String,
            url,
          );
        }
        return;
      }

      final key = target['key'] as String;
      final leaf = target['leaf'] as String?;
      if (leaf == null) {
        onAction?.call('__owner_field_update__', {'key': key, 'value': url});
      } else {
        final cur = StateResolver.resolve('\$state.$key', state);
        final base = cur is Map
            ? Map<String, dynamic>.from(cur)
            : <String, dynamic>{};
        base[leaf] = url;
        onAction?.call('__owner_field_update__', {'key': key, 'value': base});
      }
    } finally {
      ephemeral.set(uploadingKey, false);
    }
  }

  // Remote content/feed image with disk caching + fade-in (cached_network_image).
  // For decorative/content images that recur in feeds; NOT for local uploads
  // (FileInput/ImageViewer keep Image.network for blob/file paths). On web the
  // cache is browser-managed, but the fade + placeholder/error still apply.
  Widget _netImage(
    String url, {
    BoxFit? fit,
    double? width,
    double? height,
    required Widget placeholder,
    required Widget error,
  }) {
    // SVG sources (logos, brand marks, most Wikipedia assets) can't be
    // decoded by the raster pipeline — route them through flutter_svg.
    // A user can ask for ANYTHING; "the Timberwolves logo" must just work.
    // No Cloudflare transform (it's raster-only) and the loading box doubles
    // as the fallback while the vector paints.
    if (_RenderNode._isSvgUrl(url)) {
      return SvgPicture.network(
        url,
        fit: fit ?? BoxFit.contain,
        width: width,
        height: height,
        placeholderBuilder: (_) => placeholder,
      );
    }

    return CachedNetworkImage(
      // Route through Cloudflare Image Transformations (auto WebP/AVIF + resize)
      // when enabled — smaller, faster images off the S3 originals. No-op until
      // Config.optimizeImages is turned on (after the Cloudflare dashboard setup).
      // Guard against a non-finite width (the no-aspect branch passes
      // double.infinity to mean "fill"): .round() on Infinity throws, which the
      // error boundary would surface as a broken "section hit a snag" box. A
      // null width just skips the Cloudflare resize hint.
      imageUrl: Config.cfImage(
        url,
        width: (width != null && width.isFinite) ? width.round() : null,
      ),
      fit: fit,
      width: width,
      height: height,
      fadeInDuration: const Duration(milliseconds: 200),
      placeholder: (_, __) => placeholder,
      errorWidget: (_, __, ___) => error,
    );
  }

  // A deterministic gradient + glyph placeholder. Same seed → same look, so a
  // list of items reads as a set of distinct, intentional tiles rather than
  // identical grey boxes. Depends on nothing external and cannot fail.
  //
  // IN THE EVENT'S OWN COLOURS (MANUAL-LIFECYCLE-AUDIT, Journey 46): the hue
  // came from the seed, so a vintage shop in olive and gold showed pink and
  // green tiles. Now the seed only moves the shade – the accent into the
  // second accent – so the tiles still differ from each other and every one
  // is the event's.
  Widget _imagePlaceholderFill(String seed, DesignTokens tok) {
    final step = seed.isEmpty ? 2 : seed.hashCode.abs() % 5;
    final a = HSLColor.fromColor(tok.accent);
    final b = HSLColor.fromColor(tok.accent2 ?? tok.accent);
    final c1 = a.withLightness((0.38 + step * 0.05).clamp(0.30, 0.60)).toColor();
    final c2 = b.withLightness((0.28 + step * 0.04).clamp(0.22, 0.48)).toColor();
    final glyph = _placeholderGlyph(seed);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c1, c2],
        ),
      ),
      child: Center(
        child: glyph.isEmpty
            ? Icon(
                Icons.image_outlined,
                color: Colors.white.withOpacity(0.85),
                size: 28,
              )
            : Text(
                glyph,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
      ),
    );
  }

  // Up to two initials from the seed (rune-safe, so a leading emoji works too).
  String _placeholderGlyph(String seed) {
    final words = seed
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '';
    if (words.length == 1) {
      final runes = words.first.runes.toList();
      return runes.take(2).map(String.fromCharCode).join().toUpperCase();
    }
    final a = String.fromCharCode(words[0].runes.first);
    final b = String.fromCharCode(words[1].runes.first);
    return (a + b).toUpperCase();
  }

  Widget _icon(BuildContext context) {
    final tok = t(context);
    final name = node['name'] as String? ?? 'circle';
    final size = Variants.iconSize(node['size'] as String?);
    final tone = node['tone'] as String?;
    return Icon(
      _iconData(name),
      size: size,
      color: tone != null
          ? tok.toneInk(tone)
          : (_hasOwnAccent ? tok.accentInk : tok.text),
    );
  }

  // Avatar takes EITHER a photo url, an emoji/icon glyph, or a name to
  // initial — DELEGATED to _avatarCircle so this node can never again diverge
  // from the identical bubble drawn by AvatarGroup / ListRow / Tile.
  //
  // It used to treat "src" as a url unconditionally, so the very common
  // {"type":"Avatar","src":"$item.avatar"} over emoji roster data built a
  // NetworkImage("👩‍🎓"), failed, swallowed the failure in
  // onBackgroundImageError, and painted an empty tinted circle — a column of
  // blank discs, with nothing logged and no validator able to see it.
  Widget _avatar(BuildContext context) => _avatarCircle(
    context,
    StateResolver.resolveString(node['src'], state),
    label: StateResolver.resolveString(node['fallback'], state),
    size: Variants.avatarSize(node['size'] as String?),
    tone: node['tone'] as String? ?? 'accent',
  );

  // A single avatar bubble that accepts EITHER a photo url, an emoji/icon glyph,
  // or a name to initial. Shared by the avatar-heavy components (AvatarGroup,
  // ListRow assignee, Tile): photos load as a circle; a glyph/emoji sits in a
  // tinted circle; a bare name renders tidy initials. Never throws on a bad url.
  Widget _avatarCircle(
    BuildContext context,
    String src, {
    String label = '',
    double size = 36,
    String tone = 'accent',
  }) {
    final tok = t(context);
    // An IMAGE reference: absolute url, an inline data: image, or a
    // server-relative upload path. Anything else is a glyph or a name.
    if (src.startsWith('http') ||
        src.startsWith('data:image/') ||
        src.startsWith('/')) {
      return CircleAvatar(
        radius: size / 2,
        backgroundColor: tok.toneSoft(tone),
        backgroundImage: NetworkImage(src),
        onBackgroundImageError: (_, __) {},
      );
    }
    if (src.isNotEmpty) {
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tok.toneSoft(tone),
          shape: BoxShape.circle,
        ),
        child: _glyph(src, size: size * 0.55, color: tok.toneInk(tone)),
      );
    }
    final initials = _placeholderGlyph(label);
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: tok.toneSoft(tone),
      child: initials.isEmpty
          ? Icon(Icons.person, size: size / 2, color: tok.toneText(tone))
          : Text(
              initials,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: tok.toneText(tone),
                fontWeight: FontWeight.w700,
                fontSize: size / 2.6,
                fontFamily: tok.bodyFamily,
              ),
            ),
    );
  }

  // ==========================================================================
  // INDICATORS
  // ==========================================================================

  Widget _badge(BuildContext context) {
    final tok = t(context);
    final variant = node['variant'] as String?;
    final tone = _resolveTone(node);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('tight'),
        vertical: tok.space('xtight') * 0.6,
      ),
      decoration: Variants.badgeDecoration(tok, variant, tone),
      child: _maybeEditableText(
        context,
        display: StateResolver.resolveString(node['content'], state),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          fontFamily: tok.bodyFamily,
          color: Variants.badgeTextColor(tok, variant, tone),
        ),
        expr: node['content'],
        slot: 'content',
      ),
    );
  }

  Widget _alert(BuildContext context) {
    final tok = t(context);
    final variant = node['variant'] as String?;
    final tone = node['tone'] as String? ?? (_hasOwnAccent ? 'accent' : 'info');
    return Container(
      padding: tok.pad('snug'),
      decoration: Variants.alertDecoration(tok, variant, tone),
      child: _maybeEditableText(
        context,
        display: StateResolver.resolveString(node['content'], state),
        style: tok.bodyStyle(
          'sm',
          color: Variants.alertTextColor(tok, variant, tone),
        ),
        expr: node['content'],
        slot: 'content',
      ),
    );
  }

  // Resolve a numeric prop that may be a literal number OR a binding to state
  // (e.g. ProgressBar max bound to "$state.total"). Falls back for null/
  // unresolvable values so a bound numeric prop can never crash the render.
  // Parse an aspect ratio that may be a number (1.78), a named ratio the LLM
  // naturally reaches for ("video"/"square"/"portrait"…), or a "w:h" string.
  // Returns null (no aspect constraint) for anything unparseable — never throws,
  // so a stray value like "video" can't crash the whole card.
  double? _parseAspect(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    if (raw is! String) return null;
    final s = raw.trim().toLowerCase();
    final named = <String, double>{
      'square': 1.0,
      'video': 16 / 9,
      'wide': 16 / 9,
      'widescreen': 16 / 9,
      'landscape': 4 / 3,
      'portrait': 3 / 4,
      'tall': 3 / 4,
      'story': 9 / 16,
      'ultrawide': 21 / 9,
    };
    if (named.containsKey(s)) return named[s];
    if (s.contains(':')) {
      final p = s.split(':');
      final w = double.tryParse(p[0]);
      final h = p.length > 1 ? double.tryParse(p[1]) : null;
      if (w != null && h != null && h != 0) return w / h;
    }
    return double.tryParse(s);
  }

  double _numProp(dynamic raw, double fallback) {
    if (raw is num) return raw.toDouble();
    if (raw == null) return fallback;
    final resolved = StateResolver.resolve(raw, state);
    if (resolved is num) return resolved.toDouble();
    if (resolved is String) {
      final parsed = num.tryParse(resolved.trim());
      if (parsed != null) return parsed.toDouble();
    }
    return fallback;
  }

  // Tolerant numeric prop reads: a number passes through, a binding resolves, a
  // numeric string parses, and anything else (a stray token like "video", an
  // unresolved path) returns null instead of throwing. Replaces raw `as num?`
  // casts so one mistyped prop can never crash a whole card.
  double? _optDouble(dynamic raw) {
    if (raw is num) return raw.toDouble();
    if (raw == null) return null;
    final r = StateResolver.resolve(raw, state);
    if (r is num) return r.toDouble();
    if (r is String) return double.tryParse(r.trim());
    return null;
  }

  int? _optInt(dynamic raw) => _optDouble(raw)?.round();

  // INLINE STAT COUNT: let StatCard/StatRow/ProgressBar count/sum a list right on
  // the node, so authors stop minting a single-use array_count_where derived key
  // for every tile (the #5 token sink — each derived link is a stringly-typed
  // bind that silently blanks on a typo). Given {source, where?, sum?}: resolve
  // `source` to a list, optionally filter by `where` (field -> expected; a list
  // value means "in"; a "$…" RHS resolves against state), then COUNT matches or
  // SUM a numeric field. Returns null when there is no `source` (so the node's
  // own value/derived binding still wins).
  num? _statSource(Map spec) {
    final src = spec['source'] ?? spec['from'];
    if (src == null) return null;
    final rows = _filteredRows(src, spec['where']);
    final sumField = spec['sum'];
    if (sumField is String && sumField.isNotEmpty) {
      num total = 0;
      for (final r in rows) {
        final v = r[sumField];
        if (v is num) {
          total += v;
        } else if (v is String) {
          total += num.tryParse(v) ?? 0;
        }
      }
      return total;
    }
    return rows.length;
  }

  // Resolve `source` to rows and apply `where`. ONE reader for both inline
  // shapes so a `where` written for a Stat means the same thing on a Chart.
  List<Map> _filteredRows(dynamic src, dynamic where) {
    final rows = StateResolver.resolveList(src, state).whereType<Map>();
    if (where == null) return rows.toList();
    return rows.where((r) => _rowMatchesWhere(r, where)).toList();
  }

  // TWO ACCEPTED `where` SHAPES, deliberately.
  //
  //   {"status": "open"}                                  — the terse map form
  //   [{"field":"status","op":"eq","value":"open"}, …]     — the derived_keys form
  //
  // The map form came first (inline stat counts); the clause form is what every
  // derived_key in the corpus already spells, and the model writes whichever it
  // last saw. Accepting only one meant a correct-looking `where` silently
  // filtered NOTHING (a clause list has no entry whose key is a row field, so
  // the old map loop compared row["field"] against the literal "status") — a
  // Stat that reads plausibly and is wrong is worse than one that errors. Both
  // spellings now mean the same thing, and the clause form carries the full op
  // set the server's compare/3 supports.
  bool _rowMatchesWhere(Map row, dynamic where) {
    if (where is List) {
      for (final c in where) {
        if (c is! Map) continue;
        final f = c['field']?.toString();
        if (f == null) continue;
        // DATE-WINDOW clause — {"field":"due_at","window":"past"}. Same window
        // vocabulary as array_date_filter, mirrored from both engines.
        final window = c['window'];
        if (window is String && window.isNotEmpty) {
          if (!_dateInWindow(row[f], window)) return false;
          continue;
        }
        final op = c['op']?.toString() ?? 'eq';
        final expected = StateResolver.resolve(c['value'], state);
        // "all"/"any" is the author's explicit NO-FILTER sentinel, the same one
        // array_filter honours — it is what a picker's "All" option resolves
        // to, so a filter moved from a derived key onto the node keeps working.
        //
        // Deliberately NOT extended to null/"" the way array_filter does.
        // There, an unresolved value means "match everything", so
        // {"field":"created_by","value":"$context.caller_id"} returns EVERY row
        // to a viewer with no caller id — a preview or a pre-claim guest — and
        // a following array_first hands back a stranger's record. Absence stays
        // strict here: no id, no rows. Failing closed on identity is the whole
        // difference between this and the thing it replaces.
        final sentinel =
            expected is String ? expected.trim().toLowerCase() : null;
        if (sentinel == 'all' || sentinel == 'any') continue;
        if (!_whereCompare(row[f], op, expected)) return false;
      }
      return true;
    }
    if (where is! Map) return true;
    for (final entry in where.entries) {
      final key = entry.key.toString();
      var expected = entry.value;
      if (expected is String && expected.startsWith('\$')) {
        expected = StateResolver.resolve(expected, state);
      }
      final actual = row[key];
      if (expected is List) {
        if (!expected.any((e) => _looseEq(actual, e))) return false;
      } else if (!_looseEq(actual, expected)) {
        return false;
      }
    }
    return true;
  }

  // Mirrors the Elixir `compare/3` and the Dart derivation engine's `_compare`
  // exactly, so a `where` clause moved from a derived_key onto a node keeps its
  // meaning. An unknown op is FALSE (never a silent pass-through).
  bool _whereCompare(dynamic actual, String op, dynamic expected) {
    String s(dynamic v) => v == null ? '' : (v is Map ? '${v['id'] ?? ''}' : '$v');
    num n(dynamic v) {
      if (v is num) return v;
      return num.tryParse(s(v).replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
    }

    switch (op) {
      case 'eq':
        return s(actual).toLowerCase() == s(expected).toLowerCase();
      case 'neq':
        return s(actual).toLowerCase() != s(expected).toLowerCase();
      case 'contains':
        return s(actual).toLowerCase().contains(s(expected).toLowerCase());
      case 'gt':
        return n(actual) > n(expected);
      case 'gte':
        return n(actual) >= n(expected);
      case 'lt':
        return n(actual) < n(expected);
      case 'lte':
        return n(actual) <= n(expected);
      case 'in':
        return expected is List &&
            expected.any((e) => s(e).toLowerCase() == s(actual).toLowerCase());
      case 'between':
        return expected is List &&
            expected.length == 2 &&
            n(actual) >= n(expected[0]) &&
            n(actual) <= n(expected[1]);
      default:
        return false;
    }
  }

  bool _looseEq(dynamic a, dynamic b) {
    if (a == b) return true;
    if (a is num && b is num) return a == b;
    return a?.toString() == b?.toString();
  }

  // Byte-identical to the engines' date_in_window? / _dateInWindow, including
  // the Monday week start, so "this week" means one thing everywhere.
  bool _dateInWindow(dynamic raw, String window) {
    var parsed = raw is DateTime
        ? raw
        : (raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null);
    if (parsed == null) return false;
    // UTC instants map to the viewer's calendar day before truncation —
    // matches the service's _toDate and the server's caller-anchored windows.
    if (parsed.isUtc) parsed = parsed.toLocal();
    final d = DateTime(parsed.year, parsed.month, parsed.day);
    final n = DateTime.now();
    final t0 = DateTime(n.year, n.month, n.day);
    switch (window) {
      case 'today':
        return d == t0;
      case 'past':
        return d.isBefore(t0);
      case 'next_7_days':
        return !d.isBefore(t0) && d.difference(t0).inDays <= 7;
      case 'this_week':
        final monday = t0.subtract(Duration(days: t0.weekday - 1));
        return !d.isBefore(monday) &&
            !d.isAfter(monday.add(const Duration(days: 6)));
      case 'this_month':
        return d.year == t0.year && d.month == t0.month;
      case 'this_year':
        return d.year == t0.year;
      case 'last_30_days':
        return !d.isAfter(t0) && t0.difference(d).inDays < 30;
      default: // "upcoming" and any unknown window
        return !d.isBefore(t0);
    }
  }

  // ==========================================================================
  // NODE-LEVEL ROW SHAPING — `where` and `sort` on the components that RENDER
  // rows, the twin of the inline aggregation the series components got.
  //
  // A Chart could already filter and sort its own rows; the List directly below
  // it could not, and there was no principled reason for the split. So every
  // "newest first" and every "just the open ones" had to become a named
  // derived_key — 37 of them in the shipped corpus whose ONLY reader was one
  // component. Twenty were plain sorts: the doctrine's own LOGS & FEEDS rule
  // ("a timestamped list binds to a newest-first sort") could not be obeyed
  // without minting a synchronized state key for a purely visual concern.
  //
  //   {"type":"List","data_source":"$state.posts",
  //    "where":[{"field":"status","op":"eq","value":"open"}],
  //    "sort":{"by":"at","order":"desc"}}
  //
  // THIS IS NOT THE SAME THING AS THE FILTER CHIPS. `where`/`sort` are the
  // AUTHOR's — part of what the app means, fixed for every viewer, and they may
  // read $state/$local/$context. `searchable`/`filter` are the VIEWER's, and are
  // ephemeral. They compose: `where` narrows first, then the chips narrow
  // further (and derive their options from the already-narrowed rows, so a chip
  // never offers a value the author's filter has removed).
  //
  // Returns the rows untouched when neither prop is present, so nothing about
  // existing ASTs changes.
  // ==========================================================================
  List<dynamic> _shapeRows(List<dynamic> rows) {
    final where = node['where'];
    var out = rows;
    if (where != null) {
      out = out
          .where((r) => r is Map && _rowMatchesWhere(r, where))
          .toList();
    }

    final spec = node['sort'];
    String? by;
    var desc = false;
    if (spec is String && spec.isNotEmpty) {
      by = spec;
    } else if (spec is Map) {
      final raw = spec['by'] ?? spec['key'] ?? spec['field'];
      if (raw is String && raw.isNotEmpty) by = raw;
      desc = '${spec['order'] ?? 'asc'}'.toLowerCase() == 'desc';
    }
    if (by == null) return out;

    // Copy before sorting: `rows` may be the resolved state list itself, and
    // sorting in place would reorder the caller's data for every other reader.
    final sorted = List<dynamic>.from(out);
    final key = by;
    sorted.sort((a, b) {
      final av = a is Map ? a[key] : null;
      final bv = b is Map ? b[key] : null;
      // Absent values sink, in both directions — a row with no date is never
      // the "newest".
      if (av == null && bv == null) return 0;
      if (av == null) return 1;
      if (bv == null) return -1;
      final an = av is num ? av : num.tryParse('$av');
      final bn = bv is num ? bv : num.tryParse('$bv');
      final cmp = (an != null && bn != null)
          ? an.compareTo(bn)
          : '$av'.compareTo('$bv');
      return desc ? -cmp : cmp;
    });
    return sorted;
  }

  // ==========================================================================
  // INLINE SERIES — the aggregation twin of _statSource.
  //
  // _statSource let a StatCard/StatRow/ProgressBar count or sum a list right on
  // the node. The four components that consume an AGGREGATED series — Chart,
  // Leaderboard, Funnel, Sparkline — had no such path, so every one of them
  // needed a single-use `derived_keys` entry to exist at all. In the shipped
  // template corpus that was 44 derived keys across 27 apps, each one a
  // stringly-typed bind (`"data_source": "$state.points_by_assignee"`) that
  // renders BLANK, with no error anywhere, if the key is misspelled, renamed,
  // or dropped by an edit. It is the same failure class inline stats were
  // introduced to kill, and by volume it was the larger half.
  //
  // Given {source, where?, group_by | bucket+date_field, sum|avg|max|min?,
  // labels?, sort?, limit?} this builds the [{label, value}] series the four
  // components already speak. Semantics are copied from the server's
  // array_group_count / array_group_agg / array_time_bucket derivations (and
  // the Dart engine's twins) so a key moved inline reads IDENTICALLY — that
  // equivalence is the whole point, and it is what lets a derived key be
  // deleted rather than re-tuned.
  //
  // Returns null when there is no `source`, so a node's own data_source binding
  // still wins and nothing about existing ASTs changes.
  //
  // This is presentation, not state: the series is computed at paint time, has
  // no key, and NOTHING can read it — not an action, not a derived_key, not a
  // gate. That is the correct boundary. The moment something else must observe
  // the aggregate (an alert threshold, a "you're #1" banner, a scoped write),
  // it is real derived state and belongs in derived_keys with a name. Same
  // bright line as List's renderer-owned search/filter vs the $local triad.
  // ==========================================================================
  List<Map<String, dynamic>>? _seriesSource(Map spec) {
    final src = spec['source'];
    if (src == null) return null;
    final rows = _filteredRows(src, spec['where']);

    final rawGroup = spec['group_by'];
    final rawBucket = spec['bucket'];
    final rawDateField = spec['date_field'];
    final String? groupBy =
        (rawGroup is String && rawGroup.isNotEmpty) ? rawGroup : null;
    final String? bucketUnit =
        (rawBucket is String && rawBucket.isNotEmpty) ? rawBucket : null;
    final String? dateField =
        (rawDateField is String && rawDateField.isNotEmpty)
        ? rawDateField
        : null;
    final bucketing = bucketUnit != null && dateField != null;

    // `source` with no grouping is just an alias for data_source: the rows ARE
    // the series. Falling through to "no series" here would silently blank a
    // node whose author simply spelled data_source as source.
    if (!bucketing && groupBy == null) {
      return [for (final r in rows) Map<String, dynamic>.from(r)];
    }

    // Which field is aggregated, and how. Naming the aggregate IS the operator
    // ("sum": "distance"), so there is no separate `op` enum to get wrong.
    String? field;
    String op = 'count';
    for (final candidate in const ['sum', 'avg', 'max', 'min']) {
      final f = spec[candidate];
      if (f is String && f.isNotEmpty) {
        field = f;
        op = candidate;
        break;
      }
    }

    // `label_by` (Leaderboard): group on an id, NAME the row from another
    // field, so two people who share a name stay two rows and an id never
    // shows as a label (MANUAL-LIFECYCLE-AUDIT F51). The id rides as `id`,
    // which is what `me` matches.
    final rawLabelBy = spec['label_by'];
    final String? labelBy = (!bucketing && rawLabelBy is String && rawLabelBy.isNotEmpty) ? rawLabelBy : null;
    final names = <String, String>{};

    final groups = <String, List<num>>{};
    for (final r in rows) {
      // The null checks are spelled out rather than reusing `bucketing` so the
      // analyzer promotes both locals to non-null for the call below.
      final String? key = (bucketUnit != null && dateField != null)
          ? _seriesBucketKey(r[dateField], bucketUnit)
          : '${r[groupBy] ?? ''}';
      if (key == null) continue;
      (groups[key] ??= <num>[]).add(field == null ? 1 : _seriesNum(r[field]));
      if (labelBy != null && (names[key] ?? '').isEmpty) {
        final n = '${r[labelBy] ?? ''}'.trim();
        if (n.isNotEmpty) names[key] = n;
      }
    }

    var series = <Map<String, dynamic>>[
      for (final e in groups.entries)
        labelBy == null
            ? {'label': e.key, 'value': _seriesAgg(op, e.value)}
            : {'id': e.key, 'label': names[e.key] ?? '', 'value': _seriesAgg(op, e.value)},
    ];

    // `labels` fixes the order AND the spelling of the buckets, zero-filling the
    // ones no row landed in — so a status chart still shows "Blocked: 0" rather
    // than quietly omitting the column that matters most.
    final labels = spec['labels'];
    if (labels is List) {
      series = [
        for (final l in labels)
          series.firstWhere(
            (s) => s['label'] == '$l',
            orElse: () => <String, dynamic>{'label': '$l', 'value': 0},
          ),
      ];
    } else if (bucketing) {
      // Time buckets are chronological by construction (the key sorts).
      series.sort((a, b) => '${a['label']}'.compareTo('${b['label']}'));
    }

    // Explicit ordering, for the ranked cases ("top spenders", a funnel by
    // size). Default stays first-seen/chronological, matching the derivations.
    final sortSpec = spec['sort'] is String ? spec['sort'] as String : '';
    switch (sortSpec) {
      case 'value_desc':
        series.sort((a, b) => _seriesNum(b['value']).compareTo(_seriesNum(a['value'])));
        break;
      case 'value_asc':
        series.sort((a, b) => _seriesNum(a['value']).compareTo(_seriesNum(b['value'])));
        break;
      case 'label_asc':
        series.sort((a, b) => '${a['label']}'.compareTo('${b['label']}'));
        break;
      case 'label_desc':
        series.sort((a, b) => '${b['label']}'.compareTo('${a['label']}'));
        break;
    }

    final limit = _optInt(spec['limit']);
    if (limit != null && limit > 0 && series.length > limit) {
      series = series.sublist(0, limit);
    }
    return series;
  }

  // Rows for a series-consuming node: the inline aggregation when `source` is
  // present, the ordinary data_source binding otherwise.
  List<Map> _seriesRows() {
    final inline = node['source'] != null ? _seriesSource(node) : null;
    if (inline != null) return inline;
    return StateResolver.resolveList(node['data_source'], state)
        .whereType<Map>()
        .toList();
  }

  num _seriesNum(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v.trim()) ?? 0;
    return 0;
  }

  num _seriesAgg(String op, List<num> vs) {
    if (vs.isEmpty) return 0;
    switch (op) {
      case 'avg':
        return vs.reduce((a, b) => a + b) / vs.length;
      case 'min':
        return vs.reduce((a, b) => a < b ? a : b);
      case 'max':
        return vs.reduce((a, b) => a > b ? a : b);
      case 'count':
        return vs.length;
      default:
        return vs.reduce((a, b) => a + b);
    }
  }

  // Byte-identical to the engines' bucket_key/_bucketKey (including the
  // day-of-year/7 week scheme) so an inlined bucket chart and a derived one
  // label their columns the same.
  String? _seriesBucketKey(dynamic raw, String unit) {
    var d = raw is DateTime
        ? raw
        : (raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null);
    if (d == null) return null;
    // Bucket UTC instants on the viewer's wall clock (see _dateInWindow).
    if (d.isUtc) d = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    switch (unit) {
      case 'month':
        return '${d.year}-${two(d.month)}';
      case 'week':
        final doy = d.difference(DateTime(d.year, 1, 1)).inDays + 1;
        return '${d.year}-W${two(((doy - 1) ~/ 7) + 1)}';
      default:
        return '${d.year}-${two(d.month)}-${two(d.day)}';
    }
  }

  String _fmtStatNum(num n) =>
      n % 1 == 0 ? n.toInt().toString() : n.toString();

  Widget _progressBar(BuildContext context) {
    final tok = t(context);
    // Inline numerator: `source`(+`where`) counts/sums a list. Falls back to the
    // literal/bound `value`.
    final srcVal = node['source'] != null ? _statSource(node) : null;
    final value = srcVal?.toDouble() ?? _numProp(node['value'], 0);
    // Inline denominator: `of` (a list source, optional `of_where`) counts the
    // whole; else the literal/bound `max`.
    final max = node['of'] != null
        ? (_statSource({
                'source': node['of'],
                if (node['of_where'] != null) 'where': node['of_where'],
              }) ??
              0)
            .toDouble()
        : _numProp(node['max'], 100);
    final pct = max == 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
    final tone = node['tone'] as String? ?? 'accent';
    final h = Variants.progressHeight(node['size'] as String?);
    return _finiteWidth(
      context,
      ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: LinearProgressIndicator(
          value: pct,
          minHeight: h,
          backgroundColor: tok.surfaceInset,
          valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
        ),
      ),
    );
  }

  Widget _spinner(BuildContext context) {
    final tok = t(context);
    final loading = node['is_loading'] == null
        ? true
        : StateResolver.resolveBool(node['is_loading'], state);
    if (!loading) return const SizedBox.shrink();
    final s = Variants.spinnerSize(node['size'] as String?);
    final tone = node['tone'] as String? ?? 'accent';
    return Center(
      child: SizedBox(
        width: s,
        height: s,
        child: CircularProgressIndicator(
          strokeWidth: s > 30 ? 3 : 2,
          valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
        ),
      ),
    );
  }

  // Renders an icon spec as either an emoji (short string) or a named Material
  // icon. Lets components carry iconography whether the author used "🏋️" or "chart".
  // Does this string name an icon the table actually resolves? _iconData falls
  // back to Icons.circle for everything unknown, so comparing against that
  // fallback is the reliable "this is not an icon name" test.
  bool _isIconName(String s) => _iconData(s) != Icons.circle;

  Widget _glyph(String s, {double size = 20, Color? color}) {
    // Classify by what the icon table KNOWS, not by length. The old test was
    // `s.runes.length <= 2`, which silently routed every ZWJ emoji sequence to
    // the icon table — "👩‍🎓" is THREE runes (woman + ZWJ + graduation cap), so
    // the lookup missed and painted the neutral dot. Any roster/team app using
    // emoji avatars rendered a column of grey discs.
    if (_isIconName(s)) return Icon(_iconData(s), size: size, color: color);
    // Not a known name → a literal glyph. Bounded so a stray sentence in an
    // icon slot degrades to the neutral dot rather than dumping prose; 12
    // UTF-16 units clears the longest ZWJ sequences (👨‍👩‍👧‍👦 is 11) with room.
    if (s.isNotEmpty && s.length <= 12) {
      return Text(s, style: TextStyle(fontSize: size));
    }
    return Icon(Icons.circle, size: size, color: color);
  }

  Widget _statCard(BuildContext context) {
    final tok = t(context);
    final tone = node['tone'] as String? ?? (_hasOwnAccent ? 'accent' : null);
    final trend = StateResolver.resolveString(node['trend'], state);
    final trendTone = node['trend_tone'] as String? ?? 'neutral';
    final icon = StateResolver.resolveString(node['icon'], state);
    // CHIP NORMALIZATION: the icon chip tints from the BRAND unless the tone
    // is genuinely semantic — per-stat info/accent2/etc. tones turned a KPI
    // row into four differently-colored chips inside one brand.
    final accentTone = _RenderNode._semanticTones.contains(tone) ? tone! : 'accent';
    // A Stat shows ONE scalar. If value resolves to a list/map (e.g. bound to a
    // filter derivation instead of a count), show its size rather than dumping
    // the raw records — a common authoring slip that otherwise renders garbage.
    // INLINE COUNT: if there's no literal/bound value but a `source` is given,
    // count/sum it right here — no derived key needed.
    final srcCount =
        node['value'] == null ? _statSource(node) : null;
    final rawValue = srcCount ?? StateResolver.resolve(node['value'], state);
    final valueText = srcCount != null
        ? _fmtStatNum(srcCount)
        : (rawValue is List
              ? '${rawValue.length}'
              : (rawValue is Map
                    ? '${rawValue.length}'
                    : StateResolver.resolveString(node['value'], state)));
    // RENDER-PLAN: a three-up StatRow on a 320px phone left each card ~80px,
    // and the relaxed padding ate half of it — the label had ~40px and shrank
    // to a few pixels. A narrow card keeps the strip and gives the words the
    // room instead of the padding.
    return LayoutBuilder(
      builder: (context, box) => _statCardBody(
        context,
        tok,
        box.maxWidth.isFinite && box.maxWidth < 120 ? tok.pad('snug') : tok.pad('relaxed'),
        tone,
        accentTone,
        icon,
        valueText,
        trend,
        trendTone,
      ),
    );
  }

  Widget _statCardBody(
    BuildContext context,
    DesignTokens tok,
    EdgeInsets padding,
    String? tone,
    String accentTone,
    String icon,
    String valueText,
    String trend,
    String trendTone,
  ) {
    return Container(
      padding: padding,
      decoration: Variants.cardDecoration(
        tok,
        node['variant'] as String? ?? 'surface',
        tone,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon.isNotEmpty) ...[
            Container(
              padding: EdgeInsets.all(tok.space('tight')),
              decoration: BoxDecoration(
                color: tok.toneSoft(accentTone),
                borderRadius: tok.brFor('control'),
              ),
              child: _glyph(icon, size: 18, color: tok.toneInk(accentTone)),
            ),
            SizedBox(height: tok.space('snug')),
          ],
          // An overline label in a narrow grid cell must never wrap
          // letter-by-letter into a vertical strip ("MY SESSIONS" → "MY/SE/SS…").
          //
          // RENDER-PLAN: but shrinking the WHOLE label onto one line was the
          // wrong cure when the words fit. In a three-up StatRow on a 320px
          // phone "SPOTS OPEN" drew a few pixels tall — legible nowhere. Now
          // the label wraps between words when every word fits the cell, and
          // only shrinks when a single word cannot.
          Builder(builder: (context) {
            final label = StateResolver.resolveString(node['title'], state).toUpperCase();
            final style = tok.headingStyle('overline', color: tok.textMuted);
            final text = _maybeEditableText(
              context,
              display: label,
              style: style,
              expr: node['title'],
              slot: 'title',
            );
            return LayoutBuilder(
              builder: (context, c) => _wordsFit(context, label, style, c.maxWidth)
                  ? text
                  : FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: text),
            );
          }),
          SizedBox(height: tok.space('tight')),
          // THE HOST TYPES THE NUMBER (Journeys 12 and 19: a Numbers row's
          // numbers could not be typed, so a round's tally had nowhere to
          // go). A value bound to the page's own words is tap-editable in
          // edit mode like its label; a counted value stays the platform's.
          if (EditScope.of(context) && node['source'] == null && _stateOwnerKey(node['value']) != null)
            _maybeEditableText(
              context,
              display: valueText,
              style: tok.statValueStyle(),
              expr: node['value'],
              slot: 'value',
            )
          else
          // Shrink-to-fit on one line: a long value (e.g. "$231,000.00") in a
          // narrow grid cell must scale down, not wrap character-by-character.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              valueText,
              maxLines: 1,
              softWrap: false,
              // COLOR HIERARCHY: values are always ink. The tone expresses
              // itself in the icon chip and trend line — coloring every big
              // number a different status color turned KPI rows into a
              // rainbow where nothing read as primary.
              style: tok.statValueStyle(),
            ),
          ),
          if (trend.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            _maybeEditableText(
              context,
              display: trend,
              style: tok.bodyStyle(
                'sm',
                weight: 'semibold',
                color: tok.toneText(trendTone),
              ),
              expr: node['trend'],
              slot: 'trend',
            ),
          ],
          ..._statSparkline(context, accentTone),
        ],
      ),
    );
  }

  // Optional mini trend line under a stat's value. The expr (defaulting to this
  // node's "sparkline") resolves to a list of numbers OR {value} maps; renders a
  // tiny axis-less area line. `sparkExpr` lets a StatCluster cell pass its own
  // per-stat series instead of the node-level one.
  List<Widget> _statSparkline(BuildContext context, String tone,
      {dynamic sparkExpr}) {
    final raw = StateResolver.resolveList(sparkExpr ?? node['sparkline'], state);
    if (raw.isEmpty) return const [];
    final vals = <double>[];
    for (final p in raw) {
      if (p is num) {
        vals.add(p.toDouble());
      } else if (p is Map) {
        vals.add(_optDouble(p['value']) ?? 0);
      }
    }
    if (vals.length < 2) return const [];
    final tok = t(context);
    return [
      SizedBox(height: tok.space('snug')),
      SizedBox(
        height: 32,
        child: LineChart(
          LineChartData(
            gridData: const FlGridData(show: false),
            titlesData: const FlTitlesData(show: false),
            borderData: FlBorderData(show: false),
            lineTouchData: const LineTouchData(enabled: false),
            lineBarsData: [
              LineChartBarData(
                spots: [
                  for (var i = 0; i < vals.length; i++)
                    FlSpot(i.toDouble(), vals[i]),
                ],
                isCurved: true,
                color: tok.toneColor(tone),
                barWidth: 2,
                dotData: const FlDotData(show: false),
                belowBarData: BarAreaData(
                  show: true,
                  color: tok.toneColor(tone).withOpacity(0.12),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }
}

/// UX-AUDIT-4 M6 — the words of the section a picture sits in, handed down by
/// [_children] to the Images inside it (step 4 of [_pictureWords]). The
/// nearest container that has words of its own wins; one that has none passes
/// its parent's on, so a picture in a Card inside a titled Section is still
/// named by the Section.
class _PictureWords extends InheritedWidget {
  const _PictureWords({required this.words, required super.child});

  final String words;

  static String of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PictureWords>()?.words ?? '';

  @override
  bool updateShouldNotify(_PictureWords old) => old.words != words;
}

/// Does this node, or anything under it, draw an Image? Only those children
/// are wrapped in [_PictureWords], so a page without pictures pays nothing.
/// Cached per AST map: the tree's maps are the same objects from one build to
/// the next until the page changes.
final Expando<bool> _imageInsideCache = Expando<bool>('imageInside');

bool _hasImageInside(Object? n) {
  if (n is List) return n.any(_hasImageInside);
  if (n is! Map) return false;
  final cached = _imageInsideCache[n];
  if (cached != null) return cached;
  final found = n['type'] == 'Image' || n.values.any(_hasImageInside);
  _imageInsideCache[n] = found;
  return found;
}
