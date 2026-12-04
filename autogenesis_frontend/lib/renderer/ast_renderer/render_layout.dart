part of '../ast_renderer.dart';

// Page & Band shell, page deco, containers, grid, flex, card, child rendering.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _LayoutBuilders on _RenderNode {

  // ==========================================================================
  // SHELL — Page & Band  (the enterprise layout backbone)
  // ==========================================================================

  /// Page: the centered, max-width content shell. On wide viewports it caps
  /// width and centers; on phones it goes edge-to-edge. It does NOT own the
  /// scroll view (the host screen does) so multiple stacked bands scroll as one.
  Widget _page(BuildContext context) {
    final wide = isWide(context);
    final declared = (node['children'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
    // UX-AUDIT M5: WHERE THE DROP LIVES. A page with a section that is ABOUT
    // what the event leaves behind (`role: "memories"`, declared or read by
    // the platform) hosts the drop INSIDE it — under that section's own
    // heading and words, beside whatever else the occasion keeps there — and
    // only a page with no such section gets it as a block of its own. The
    // starting pages used to answer this with a one-photo picker of their own;
    // the drop takes twenty at a time, plays video, and carries the hearts,
    // Save all and the host's approval, so a page should never out-build it.
    // COMPONENT-CONTRACT-PLAN §5: a page that PLACES the drop (a PhotoDrop
    // block, anywhere on this screen) gets no second one from the renderer.
    final placed = _placesPhotoDrop(declared);
    final dropHost = (!placed && !EditScope.of(context) && _platformMemories() != null)
        ? _memoryDropHost(declared)
        : -1;
    final children = [
      for (var i = 0; i < declared.length; i++)
        i == dropHost
            ? <String, dynamic>{...Map<String, dynamic>.from(declared[i]), kHostsMemoryDrop: true}
            : declared[i],
      // FACTS-HANDOFF §1: the platform's own leave-behind home, appended as a
      // synthetic top-level child when this event has one and the page did not
      // build a gallery of its own. NOT IN THE TREE — nothing is generated,
      // nothing is persisted, and an edit-mode session never sees it — but a
      // child here rather than a band bolted under the renderer, because that
      // is what makes it fold, rank and sort with everything else: it lands
      // last before the event and FIRST once the event is over, which is the
      // after-page order the platform already declares (photos rank 1).
      // Not in edit mode: the owner styles and deletes things that are IN the
      // tree, and offering them a handle on a block that is not there is a
      // control that quietly does nothing.
      if (!placed && !EditScope.of(context) && _platformMemories() != null && dropHost == -1)
        const <String, dynamic>{'type': kMemoryDropType, 'nid': kMemoryDropType},
    ];
    // COMPONENT-CONTRACT-PLAN §1: the page is its own screen, drawn in the
    // tree's order. The platform folds and ranks nothing.
    final order = _phaseOrder(context, children);
    // OCCASION-PLAN §1: what each section is ABOUT. Empty on every page the
    // platform cannot read confidently, and the bar simply does not appear.
    final roles = _sectionRoles();
    final anchors = AnchorScope.maybeOf(context);
    // TOP BREATHING-ROOM: a FIXED platform gap below the chrome bar (the same
    // for every app regardless of its theme density), so a generated app's
    // content sits exactly as far under the tool row as the platform screens.
    // Bands are inset panels (never bleed to the top edge — see _band).
    final topGap = kChromeHorizontalPadding;
    // THE EVENT'S COLUMN ([kEventColumnWidth], Journey 17), whatever width
    // the page declares: most ASTs bake an old app-era width (~1120) and a
    // declared width is never the event's to set. A host panel still says
    // how much room it really has.
    final maxWidth = HostPageWidthScope.of(context) ?? kEventColumnWidth;

    // Publish the page's content width so descendant Bands center their content
    // to the SAME column as the page's bare content (consistent across screens).
    Widget page(Widget child) => PageWidthScope(width: maxWidth, child: child);

    // On phones: no width capping, but bare (non-Band) content gets a real
    // horizontal GUTTER — without it, text starts and ends at the physical
    // screen edge. Bands keep full-bleed backgrounds and pad themselves.
    if (!wide) {
      // The PLATFORM gutter, not a theme-scaled token. space('relaxed') is
      // 4 * the density unit, i.e. 14 / 16 / 20px depending on the app's own
      // theme — so the distance to the screen edge changed per app, and never
      // actually hit the 24px the surrounding comments claim. Apps and
      // Timeline use kChromeHorizontalPadding at every width; so does this now.
      const gutter = kChromeHorizontalPadding;
      final gap = t(context).space(node['gap'] as String? ?? 'snug');
      final mastIdx = _mastheadIndex(context, children, order);
      final laid = <Widget>[];
      for (var k = 0; k < order.length; k++) {
        final i = order[k];
        final prev = k > 0 ? children[order[k - 1]] : null;
        final prevSpacer = prev != null && prev['type'] == 'Spacer';
        final thisSpacer = children[i]['type'] == 'Spacer';
        if (k > 0 && !prevSpacer && !thisSpacer) {
          laid.add(SizedBox(height: gap));
        }
        final childNode =
            i == mastIdx ? _asMasthead(children[i]) : children[i];
        // DECORATE-PLAN: the host's decorations, pinned to this block.
        Widget w = _withDecor(context, _child(context, childNode, i), childNode, i);
        if (children[i]['type'] != 'Band') {
          w = Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: w,
          );
        }
        // OCCASION-PLAN §1: a roled section registers a RESERVED anchor so
        // the jump bar can reach it. An `anchor` the page declared itself is
        // untouched — this is a second marker around the same widget, not a
        // replacement, so a section can be both.
        final sectionNid = '${children[i]['nid'] ?? ''}';
        if ((roles[sectionNid] ?? '').isNotEmpty && anchors != null) {
          w = _AnchorMarker(
            anchor: roleAnchor(sectionNid),
            registry: anchors,
            child: w,
          );
        }
        laid.add(w);
      }
      // THE ARTWORK MEETS THE TOP (owner, Sep 27 2026). The breathing room
      // below the chrome is for a page that opens on text; above an artwork
      // banner it was a strip of the page's own ground – with a photo cover,
      // a grey band of its blurred copy – before the picture began.
      if (topGap > 0 && mastIdx == null) laid.insert(0, SizedBox(height: topGap));
      final beforeJoin = laid.length;
      _prependJoinCard(context, laid);
      if (mastIdx != null && laid.length > beforeJoin) laid.insert(1, SizedBox(height: topGap));
      // The artwork is already the masthead's ground; a second band above it is
      // the doubling this exists to remove.
      if (mastIdx == null) _prependMotifHero(context, laid);
      return page(_contentColumn(context, laid));
    }

    // On the web/wide: ONE COLUMN at every width (the event sits in a panel
    // beside the desk and messages, so a laptop shows the page a device does).
    // What wide still changes: the cap, the gutter, and "span":"full" children
    // standing as their own full-width bands.
    final bandGap = t(context).space(node['gap'] as String? ?? 'snug');

    // ONE COLUMN, ONE GUTTER — this must match the platform chrome EXACTLY, at
    // every width.
    //
    // The platform surfaces are CenteredContent(kChromeMaxWidth) wrapping a
    // kChromeHorizontalPadding inset. That is two separate guarantees: cap the column AND never touch the edge. This used
    // to cap only, which is invisible above ~1250px — the cap binds and both
    // sides land on kChromeInnerWidth — and plainly wrong below it, where the
    // cap goes inert and a page hugged the edges while the tabs beside it kept
    // their 24px. Constrain to the OUTER width and inset, so the two agree at
    // every size instead of only at large ones.
    Widget capCenter(Widget w) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth + (kChromeHorizontalPadding * 2),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kChromeHorizontalPadding,
          ),
          child: w,
        ),
      ),
    );

    // Group consecutive flowable children into "bands", split at every
    // full-span child (which is its own full-width band).
    final bands = <Widget>[];
    final flow = <Widget>[];

    void flushFlow() {
      if (flow.isEmpty) return;
      final col = <Widget>[];
      for (var i = 0; i < flow.length; i++) {
        if (i > 0) col.add(SizedBox(height: bandGap));
        col.add(flow[i]);
      }
      bands.add(capCenter(Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: col,
      )));
      flow.clear();
    }

    final mastIdx = _mastheadIndex(context, children, order);

    for (final i in order) {
      final c = children[i];
      if (c['type'] == 'Spacer') continue; // spacing is owned by the layout here
      final childNode = i == mastIdx ? _asMasthead(c) : c;
      // DECORATE-PLAN: the host's decorations, pinned to this block.
      final w = _withDecor(context, _child(context, childNode, i), childNode, i);
      // A masthead is full-bleed by definition, so it joins `bands` uncapped
      // rather than waiting for a "span":"full" the template never declared.
      if (i == mastIdx) {
        flushFlow();
        bands.add(w);
      } else if (_isFullSpanChild(c) || _isLeadingPageChrome(c, i)) {
        flushFlow();
        bands.add(c['type'] == 'Band' ? w : capCenter(w));
      } else {
        flow.add(w);
      }
    }
    flushFlow();

    final laid = <Widget>[];
    // The artwork meets the top here too (see the narrow path).
    if (topGap > 0 && mastIdx == null) laid.add(SizedBox(height: topGap));
    for (var i = 0; i < bands.length; i++) {
      if (i > 0) laid.add(SizedBox(height: bandGap));
      laid.add(bands[i]);
    }
    final beforeJoin = laid.length;
    _prependJoinCard(context, laid);
    if (mastIdx != null && laid.length > beforeJoin) laid.insert(1, SizedBox(height: topGap));
    if (mastIdx == null) _prependMotifHero(context, laid);
    return page(_contentColumn(context, laid));
  }

  // VISUAL-PLAN — the event's hero band.
  //
  // Inserted as the FIRST child of the page's own content column, ahead of the
  // platform top gap, so it scrolls away with the page instead of standing over
  // it as fixed chrome. It goes into `laid` directly rather than through the
  // gutter or the wide column cap, because it is full-bleed by design: the same
  // motif as the page ground, drawn louder, and the server has already clamped
  // how much louder.
  //
  // Draws nothing when there is no scope, no hero, or no motif — which is every
  // event that predates this and every one still generating.
  // THE MASTHEAD — is the page's own first block already a hero?
  //
  // 65 of the 83 shipped templates open with a Band carrying a background, and
  // every fact in it (title, date, details, countdown) is one the platform
  // owns. Drawing MotifHero above one gives an event TWO banners: a decorative
  // strip, then the real header underneath it in a flat gradient.
  //
  // So when the page leads with such a Band and the event has artwork, the
  // artwork becomes that Band's ground instead of a second block above it.
  // Nothing is removed: the Band and every child in it still render, still
  // edit, still respond. It is one banner instead of two.
  //
  // Deliberately NOT taken when the Band carries a background_image — that is
  // the host's own hand-picked picture and it outranks generated artwork, the
  // same rule MotifBackground already follows for the page ground.
  //
  // A BANNER WITH NO FILL IS ONE TOO (COVER-PLAN §1, owner Sep 28 2026). It
  // used to need a background, so setting the opening banner to None moved
  // the cover out of it into a separate strip above – the host changed a
  // colour and the picture jumped. Under a cover the banner now sits on the
  // page background whatever its fill, so its fill no longer decides where
  // the picture goes.
  int? _mastheadIndex(BuildContext context, List children, List<int> order) {
    if (children.isEmpty || order.isEmpty) return null;
    // The block that actually RENDERS first, which is not always children[0]:
    // PagePhase reorders, and it reorders on a live event (where the server
    // sends section phases) and not in a template preview. Keying off the
    // declared index made the same page merge in one place and not the other.
    final idx = order.first;
    if (idx < 0 || idx >= children.length) return null;
    final first = children[idx];
    if (first is! Map || first['type'] != 'Band') return null;
    final img = StateResolver.resolveString(first['background_image'], state);
    if (img.isNotEmpty) return null;
    final scope = MotifScope.of(context);
    final hero = scope?.hero;
    final cover = scope?.cover;
    if ((hero == null || hero.isEmpty) && (cover == null || cover.isEmpty)) {
      return null;
    }
    return idx;
  }

  // The same node with one private marker on it. A COPY, so nothing in the
  // stored tree changes and the style sheet still edits the background the
  // host actually declared - which is what the page falls back to the moment
  // the artwork is switched off.
  Map _asMasthead(Map raw) => {...raw, '__masthead': true};

  void _prependJoinCard(BuildContext context, List<Widget> laid) {
    final channel = StateResolver.resolveString(r'$context.event.channel', state);
    // Only an event with a way in online has one of these. An in-person event —
    // and every event that predates the channel axis — gets nothing.
    if (channel != 'virtual' && channel != 'hybrid') return;

    final url = StateResolver.resolveString(r'$context.event.join_url', state);
    final locked = StateResolver.resolveString(r'$context.event.join_locked', state);
    // CALLS-PLAN §2.5: a guest's link is their own Mimi address, so the
    // service comes from the server; a host still holds the raw link.
    final service = StateResolver.resolveString(r'$context.event.join_service', state);
    // No link and nothing holding one back means the host has not added one.
    // Saying so on the guests' page would tell them about a gap they cannot
    // close; the host is told, on the desk, by EventBrief.details_row.
    if (url.isEmpty && locked.isEmpty) return;

    laid.insert(
      0,
      _JoinCard(
        tok: t(context),
        platform: url.isEmpty ? '' : (service.isNotEmpty ? service : _RenderNode._joinPlatformName(url)),
        lockedLine: url.isEmpty ? _RenderNode._joinLockedLine(locked) : '',
        hybrid: channel == 'hybrid',
        date: StateResolver.resolveString(r'$context.event.date', state),
        startTime: StateResolver.resolveString(r'$context.event.start_time', state),
        endTime: StateResolver.resolveString(r'$context.event.end_time', state),
        startsAt: StateResolver.resolveString(r'$context.event.starts_at', state),
        // CALLS-PLAN §2: a guest's own link, opened from their own event, is
        // them – `me=1` lets the page skip "Joining as …?". A host's raw link
        // is left exactly as it is.
        onOpen: url.isEmpty ? null : () => openExternalUrl(url.contains('/j/') ? '$url?me=1' : url),
      ),
    );
  }

  void _prependMotifHero(BuildContext context, List<Widget> laid) {
    final scope = MotifScope.of(context);
    final hero = scope?.hero;
    final cover = scope?.cover;
    final band = scope?.band;
    // A picture with no generated artwork is still a hero — EVENT-IMAGE-PLAN §4
    // lets an event have one without ever having had the other. MOTION-PLAN §11
    // adds a third: a band ground and no motif is a hero too.
    if ((hero == null || hero.isEmpty) &&
        (cover == null || cover.isEmpty) &&
        (band == null || band.isEmpty)) {
      return;
    }

    laid.insert(
      0,
      MotifHero(
        svg: hero,
        tokens: t(context),
        motif: scope?.motif,
        display: scope?.display,
        cover: (cover != null && cover.isNotEmpty) ? cover : null,
        band: (band != null && band.isNotEmpty) ? band : null,
        figures: scope?.figures,
        coverAspect: scope?.coverAspect,
        coverFocus: scope?.coverFocus,
        coverCredit: scope?.coverCredit,
        coverZoom: scope?.coverZoom ?? 1,
        coverTint: scope?.coverTint,
        coverDrift: scope?.coverDrift ?? false,
        height: scope?.heroHeight ?? 132,
        // UX-AUDIT-4 M6: a cover picture is spoken as the event's title.
        label: scope?.title,
      ),
    );
  }

  // A Page child that spans ALL columns rather than dropping into one column.
  // Full-span is OPT-IN: nothing takes the whole row on wide by default — every
  // top-level child (Bands, PageHeaders, Headings, Sections, Cards, Lists…)
  // flows into the balanced column masonry. Pin a child to the full width only
  // when it earns it, with "span":"full" — a hero you truly want full-bleed, a
  // wide Table/Chart, or a StatCluster dashboard strip that would strand a
  // taller neighbour if boxed into one column. This unlearns the old habit
  // where Bands/PageHeaders/Headings/Toolbars/Dividers/StatClusters auto-spanned
  // and every app opened with a full-row banner.
  /// UX-AUDIT M5: the index of the top-level Section that should host the
  /// platform's drop — the first one ABOUT what the event leaves behind,
  /// whether the page declared that (`role: "memories"`) or the platform read
  /// it so — or -1 when the page has none and the drop stands on its own.
  bool _placesPhotoDrop(Object? n) {
    if (n is Map) {
      if (n['type'] == 'PhotoDrop') return true;
      return n.values.any(_placesPhotoDrop);
    }
    if (n is List) return n.any(_placesPhotoDrop);
    return false;
  }

  int _memoryDropHost(List<Map> children) {
    final roles = _sectionRoles();
    for (var i = 0; i < children.length; i++) {
      final c = children[i];
      if (c['type'] != 'Section') continue;
      if (c['role'] == 'memories' || roles['${c['nid'] ?? ''}'] == 'memories') return i;
    }
    return -1;
  }

  /// OCCASION-PLAN §1: what each top-level section is ABOUT, keyed by nid.
  /// `const {}` whenever the platform sent nothing, which is every page it
  /// cannot read confidently — the jump bar simply does not appear.
  Map<String, String> _sectionRoles() {
    final raw = StateResolver.resolve(r'$context.event.section_roles', state);
    if (raw is! Map || raw.isEmpty) return const <String, String>{};
    final out = <String, String>{};
    raw.forEach((k, v) {
      final r = '$v';
      if (r.isNotEmpty) out['$k'] = r;
    });
    return out;
  }

  /// The order the page's top-level children render in, as indices into
  /// `children` (never positions: `_child` builds the edit-mode json path
  /// from the index). COMPONENT-CONTRACT-PLAN §1: the tree's own order – each
  /// page is its own screen.
  ///
  /// The platform's own photo drop (a page with no gallery of its own) is a
  /// memory: it shows once the event is over, and leads.
  List<int> _phaseOrder(BuildContext context, List<Map> children) {
    final declared = List<int>.generate(children.length, (i) => i);
    if (EditScope.of(context) && !PhaseViewScope.active(context)) return declared;

    final after = _pageNow(context) == 'after';
    final drop = declared.where((i) => '${children[i]['nid'] ?? ''}' == kMemoryDropType).toList();
    final rest = declared.where((i) => '${children[i]['nid'] ?? ''}' != kMemoryDropType).toList();
    return after ? [...drop, ...rest] : rest;
  }

  /// Plans or Memories: the page tab being edited, else the page this viewer
  /// is on (`page` on the payload; an older server's `phase` reads the same).
  String _pageNow(BuildContext context) {
    final tab = PhaseViewScope.of(context);
    if (tab.isNotEmpty) return tab == 'after' ? 'after' : 'before';
    final page = StateResolver.resolveString(r'$context.event.page', state);
    if (page == 'before' || page == 'after') return page;
    return StateResolver.resolveString(r'$context.event.phase', state) == 'after' ? 'after' : 'before';
  }

  bool _isFullSpanChild(Map c) => c['span'] == 'full';

  // The ONE exception to opt-in full-span: a PageHeader or Toolbar in the FIRST
  // slot. That is not content competing for column space, it is the page's
  // title block — the thing every screen below it belongs to. Boxed into a
  // column it reads as a card that happens to contain the page title, sitting
  // beside the content it is supposed to introduce.
  //
  // Deliberately narrow, so the "unlearn" above still holds: a Band, a Heading,
  // a StatCluster, or a PageHeader anywhere OTHER than first still flows into
  // the masonry and still needs "span":"full" to claim the row.
  // EVENT-PAGE-PLAN §3: and the page's OPENING BANNER – a leading Band with a
  // background, the one every shell and most templates open on (the event's
  // name, day, host and, now, the answer). It is the page's header, not a
  // section competing to lead: on an event that reads as "on today" the
  // phase sort put the bring list and the photos above it, so a guest opened
  // the page in the middle of it with the name and the Going button below.
  bool _isLeadingPageChrome(Map c, int index) =>
      index == 0 &&
      (c['type'] == 'PageHeader' ||
          c['type'] == 'Toolbar' ||
          (c['type'] == 'Band' && c['background'] != null && c['background'] != 'none'));

  /// Band: a full-bleed horizontal section with an optional background, used to
  /// create the alternating-section rhythm of real sites. The background is
  /// token-only (never raw color): surface | alt | inset | accent | accent-soft.
  /// Inner content is re-centered to a content width so text never runs full-bleed.
  //
  // THE OPENING BANNER'S COVER (COVER-PLAN §4, owner Sep 29 2026). Where the
  // cover sits against the banner's words and how big it is are the host's:
  // "cover_layout" (top | left | right | card | over | none) and "cover_size"
  // (small | medium | large | full), on the banner, both absent = Auto. The
  // banner's words move as one piece. Only "over" draws them on the picture
  // (Journey 17: with Frame in, words over the photo were the cover layout
  // still missing) – on its lower part, over a shade the platform lays, in
  // light ink.
  //
  // A PHOTO KEEPS ITS SHAPE AT EVERY SIZE (owner, Sep 27 2026: "why is it not
  // consistent" – the photo was a whole picture on the home card and a sliver
  // of bars here). A smaller cover is a narrower one at the same Shape, never
  // a new crop, so the size cannot fight Frame or Shape. What this adds to
  // that ruling is the wide window's default: at the full width of a 1200
  // panel a 2:1 photo was 600 tall and the name and Going were below the
  // first screen, so Auto there is Medium – about half the screen's height.
  Widget _band(BuildContext context) {
    if (node['__masthead'] != true) return _bandBody(context);
    final scope = MotifScope.of(context);
    final photo = (scope?.cover ?? '').isNotEmpty;
    final rawAspect = photo ? scope?.coverAspect : null;
    final aspect = rawAspect != null && rawAspect > 0 ? rawAspect : null;
    final layout = _coverLayout(context, aspect);
    // The words alone at the top; the cover is only the page's background.
    if (layout == 'none') return _bandBody(context, lead: (widget: const SizedBox.shrink(), height: 0.0));
    final art = _mastheadArt(context);
    if (art == null) return _bandBody(context);
    if (layout == 'left' || layout == 'right') {
      return _coverBeside(context, art, right: layout == 'right', aspect: aspect);
    }
    if (layout == 'over') return _coverOver(context, art, aspect);
    return LayoutBuilder(
      builder: (context, box) => _bandBody(
        context,
        lead: _coverLead(
          context,
          art,
          box.hasBoundedWidth ? box.maxWidth : MediaQuery.sizeOf(context).width,
          aspect,
          card: layout == 'card',
        ),
      ),
    );
  }

  // The layout in force. Beside needs the room of a wide window: on a device
  // the picture goes on top whatever was picked. AUTO: on top, except a square
  // photo on a wide window, which sits beside the words (MEDIA-AUDIT V3 –
  // across a desktop page a square picture was taller than the screen before
  // a single word showed).
  String _coverLayout(BuildContext context, double? aspect) {
    final wide = isWide(context);
    final declared = '${node['cover_layout'] ?? ''}';
    switch (declared) {
      case 'top':
      case 'card':
      case 'over':
      case 'none':
        return declared;
      case 'left':
      case 'right':
        return wide ? declared : 'top';
    }
    return wide && aspect != null && aspect <= 1.01 ? 'left' : 'top';
  }

  // The size in force: the host's, else Medium on a wide window and Full on
  // a device (today's: the whole width at the photo's shape).
  String _coverSize(BuildContext context) {
    final declared = '${node['cover_size'] ?? ''}';
    if (_kCoverShare.containsKey(declared)) return declared;
    return isWide(context) ? 'medium' : 'full';
  }

  // The picture's box inside [room]. A photo at its shape: Full is as wide as
  // the room allows (half the row beside the words); the others are as tall as
  // their share of the screen, narrower when that is shorter than Full. A
  // drawing has no shape of its own, so its size is a height (a square beside
  // the words); with no size picked it is the height the event asked for, as
  // before.
  Size _coverBoxSize(BuildContext context, double room, double? aspect, {bool beside = false}) {
    final size = _coverSize(context);
    final screen = MediaQuery.sizeOf(context).height;
    final share = _kCoverShare[size]!;
    final widest = beside ? room * 0.5 : room;
    if (aspect != null) {
      if (size == 'full') return Size(widest, widest / aspect);
      final h = math.min(share * screen, widest / aspect);
      return Size(h * aspect, h);
    }
    if (beside) {
      final side = size == 'full' ? widest : math.min(math.max(160.0, share * screen), widest);
      return Size(side, side);
    }
    if ('${node['cover_size'] ?? ''}'.isEmpty) {
      return Size(room, _fitArtLead(context, MotifScope.of(context)?.heroHeight ?? 132));
    }
    return Size(room, math.max(132.0, share * screen));
  }

  // What stands above the banner's words: the picture, on top or as a card,
  // as one full-width block, and how tall that block is.
  ({Widget widget, double height}) _coverLead(
    BuildContext context,
    Widget art,
    double width,
    double? aspect, {
    required bool card,
  }) {
    final tok = t(context);
    if (card) {
      // A CARD: rounded, inside the page's own column, with the page
      // background (the cover's blur, by default) around it – the opening
      // screen's look.
      const gutter = kChromeHorizontalPadding;
      final column = PageWidthScope.of(context) ?? kEventColumnWidth;
      final room = math.min(width - gutter * 2, column);
      final box = _coverBoxSize(context, room, aspect);
      final below = tok.space('snug');
      return (
        widget: Padding(
          padding: const EdgeInsets.only(top: gutter),
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: box.width,
              height: box.height,
              child: _coverPicture(context, art, radius: BorderRadius.circular(tok.radiusFor('surface'))),
            ),
          ),
        ),
        height: gutter + box.height + below,
      );
    }
    // ON TOP: flush with the top of the page, the full width at Full; a
    // smaller photo is centred, its lower corners rounded so it reads as a
    // picture on the background rather than a strip cut short.
    final box = _coverBoxSize(context, width, aspect);
    final narrower = box.width < width - 1;
    final r = Radius.circular(tok.radiusFor('surface'));
    return (
      widget: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: box.width,
          height: box.height,
          child: _coverPicture(
            context,
            art,
            radius: narrower ? BorderRadius.only(bottomLeft: r, bottomRight: r) : null,
          ),
        ),
      ),
      height: box.height,
    );
  }

  // The picture and the marks it owes: the drawing's word over a drawing,
  // GIPHY's mark (a CONDITION of their free tier wherever their picture
  // shows, Cover.attribution/1) and the stock photographer (MEDIA-AUDIT U6).
  // The mark sits half way down, below the floating buttons over the top of
  // the page; the credit at the bottom-left.
  Widget _coverPicture(BuildContext context, Widget art, {BorderRadius? radius, bool under = false}) {
    final scope = MotifScope.of(context);
    final tok = t(context);
    final photo = (scope?.cover ?? '').isNotEmpty;
    // [under]: the banner's words are drawn over this picture's lower part,
    // so the drawing's own word stays off it and the credit moves to the top.
    Widget picture = LayoutBuilder(
      builder: (context, box) => Stack(
        fit: StackFit.expand,
        children: [
          art,
          // The declared glyph belongs over the DRAWING, never over the
          // words: the platform can only guarantee ink against what it put
          // behind the text, and this is decoration.
          if (scope?.display != null && !under)
            IgnorePointer(
              child: MotifDisplay(display: scope!.display, tokens: tok, motif: scope.motif),
            ),
          if (coverNeedsGiphyMark(scope?.cover))
            Positioned(
              top: math.max(8.0, box.maxHeight * 0.5 - 20),
              right: 8,
              child: const GiphyMark(),
            ),
          if (photo && scope?.coverCredit != null)
            under
                // On a device the event's buttons float over the top of the
                // page, so the credit sits under their row (walk, Journeys
                // 35–36: under the toolbar, and on the kicker).
                ? Positioned(right: 8, top: isWide(context) ? 8 : _kCreditTopNarrow, child: PhotoCredit(name: scope!.coverCredit!))
                : Positioned(left: 8, bottom: 8, child: PhotoCredit(name: scope!.coverCredit!)),
        ],
      ),
    );
    if (radius != null) picture = ClipRRect(borderRadius: radius, child: picture);
    return picture;
  }

  // ON THE PICTURE: the picture is the banner. It fills the band's width at
  // its Size (Auto: about two thirds of the screen on a wide window, its own
  // shape on a device, never shorter than the words need), a shade rises from
  // its lower half, and the banner's words – drawn exactly as always – sit on
  // it in light ink. The shade is the platform's, so the words read on any
  // photograph; the host never has to judge it.
  Widget _coverOver(BuildContext context, Widget art, double? aspect) {
    final tok = t(context);
    final scope = MotifScope.of(context);
    final credited = (scope?.cover ?? '').isNotEmpty && scope?.coverCredit != null;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.hasBoundedWidth ? box.maxWidth : MediaQuery.sizeOf(context).width;
        final screen = MediaQuery.sizeOf(context).height;
        final declared = '${node['cover_size'] ?? ''}';
        final share = _kCoverShare[declared] ?? (isWide(context) ? 0.62 : null);
        final shaped = aspect != null ? width / aspect : screen * 0.5;
        final height = math.max(320.0, share != null ? share * screen : math.min(shaped, screen * 0.7));
        return Stack(
          children: [
            Positioned.fill(child: _coverPicture(context, art, under: true)),
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00000000), Color(0x00000000), Color(0x8C000000), Color(0xD9000000)],
                      stops: [0.0, 0.35, 0.7, 1.0],
                    ),
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: Padding(
                  // Words taller than the picture start below the credit.
                  padding: EdgeInsets.only(top: credited ? (isWide(context) ? 36.0 : _kCreditTopNarrow + 28) : 0),
                  child: TokenScope(
                    tokens: tok.withBrightness(Brightness.dark),
                    child: _bandBody(context, lead: (widget: const SizedBox.shrink(), height: 0.0)),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // BESIDE: the picture at one side, the banner – its own words and buttons,
  // drawn exactly as always – beside it, at least as tall as the picture.
  Widget _coverBeside(BuildContext context, Widget art, {required bool right, double? aspect}) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.hasBoundedWidth ? box.maxWidth : MediaQuery.sizeOf(context).width;
        final size = _coverBoxSize(context, width, aspect, beside: true);
        final picture = SizedBox(
          width: size.width,
          height: size.height,
          child: _coverPicture(context, art),
        );
        final words = Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: size.height),
            child: _bandBody(context, lead: (widget: const SizedBox.shrink(), height: 0.0)),
          ),
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: right ? [words, picture] : [picture, words],
        );
      },
    );
  }

  // [lead] is what stands above the words on the opening banner (the cover
  // on top or as a card; nothing when it is beside them or not in the
  // banner); null draws an ordinary band.
  Widget _bandBody(BuildContext context, {({Widget widget, double height})? lead}) {
    final tok = t(context);
    final wide = isWide(context);
    final bg = _bandBackground(tok, node['background'] as String?);
    final padV = node['pad_y'] as String? ?? 'section';
    // Narrow default bumped to 'relaxed' so band text sits on the SAME 24px
    // gutter as the page's bare content (see _page) — one aligned column.
    final padH = node['pad_x'] as String? ?? (wide ? 'loose' : 'relaxed');
    // The band's words and blocks keep to the page's column, so they line up
    // with the page's bare content. A declared content_width is an app-era
    // width and no longer moves them off it (Journey 17: [kEventColumnWidth]).
    final contentWidth =
        HostPageWidthScope.of(context) ??
        PageWidthScope.of(context) ??
        kEventColumnWidth;

    // ONE BACKGROUND BEHIND THE WHOLE PAGE (COVER-PLAN §1, owner Sep 28 2026).
    // The opening banner under a cover sits on the page background – the
    // cover's own blur, unless the host chose another – in the page's own
    // text colours, instead of painting its fill between the picture and the
    // page: that was three unrelated layers and two seams. "fill":"own" (the
    // banner's "Behind the words") paints the fill as before; the declared
    // background is kept either way, so switching back loses nothing.
    final masthead0 = node['__masthead'] == true;
    final onPage = masthead0 && node['fill'] != 'own';

    // A saturated/dark band flips the content to the on-accent color ramp so
    // text stays legible without the template hand-tuning every color.
    final onAccentBand = node['background'] == 'accent' && !onPage;
    final inner = SurfaceScope(
      onAccent: onAccentBand,
      child: _contentColumn(context, _gappedChildren(context)),
    );

    // Accent hero bands get a diagonal gradient (depth) instead of a flat fill.
    BoxDecoration? decoration = onAccentBand
        ? BoxDecoration(gradient: tok.accentGradient)
        : (bg != null ? BoxDecoration(color: bg) : null);

    // Optional image backdrop — the identity layer (team logo, texture, hero
    // photo). The scrim washes the IMAGE toward the band/surface color, never
    // the content, so any picture a user picks stays readable by default.
    // Raster only (SVG sources are skipped; the wikimedia repair rasterizes
    // the common case server-side).
    final bgImage = StateResolver.resolveString(
      node['background_image'],
      state,
    );
    if (bgImage.isNotEmpty && !_RenderNode._isSvgUrl(bgImage)) {
      final tile = node['background_fit'] == 'tile';
      final scrim = ((_optDouble(node['scrim']) ?? 0.45).clamp(
        0.0,
        0.92,
      )).toDouble();
      decoration = BoxDecoration(
        color: bg ?? tok.surface,
        image: DecorationImage(
          image: CachedNetworkImageProvider(bgImage),
          fit: tile ? null : BoxFit.cover,
          repeat: tile ? ImageRepeat.repeat : ImageRepeat.noRepeat,
          colorFilter: ColorFilter.mode(
            (bg ?? tok.surface).withOpacity(scrim),
            BlendMode.srcATop,
          ),
        ),
      );
    }

    // THE MASTHEAD (see _mastheadIndex): this Band is the page's own opening
    // banner and the event has artwork, so the artwork becomes its BACKGROUND.
    //
    // Deliberately a WRAPPER rather than a replacement. The first version laid
    // the masthead out itself and rebuilt the band's content inside its own
    // Column, and on a live event that shipped a banner with the artwork and
    // NONE of its own words — no title, no date, no details, no countdown. I
    // never proved which layer swallowed them, which is exactly why this is
    // built so the question cannot arise: the band renders the same box it has
    // always rendered (same Container, same padding, same content column, same
    // on-accent scope) and the masthead only supplies what is BEHIND it.
    //
    // Contrast is therefore unchanged by construction: by the time the ramp
    // reaches the type it is the same colour the template chose, and the
    // platform never measures its ink against generated pixels.
    final masthead = masthead0 && lead != null;
    // The picture above the words (see _band).
    final artLead = masthead ? lead.height : 0.0;

    // WIDE: the band becomes an INSET PANEL — capped to the page column and
    // rounded — instead of bleeding to the viewport edges. This lines every
    // screen up on the same gutters (the aligned look the platform's own
    // wide chrome uses); narrow keeps the full-bleed banner feel.
    final bandBox = Container(
      width: double.infinity,
      clipBehavior: decoration != null && !masthead
          ? Clip.antiAlias
          : Clip.none,
      // A masthead paints NOTHING itself — its fill has moved into the ramp
      // behind it, and a rounded clip would cut the drawing it sits on.
      decoration: masthead
          ? null
          : (decoration != null
                ? decoration.copyWith(
                    borderRadius: BorderRadius.circular(
                      tok.radiusFor('surface'),
                    ),
                  )
                : decoration),
      padding: EdgeInsets.fromLTRB(
        tok.space(padH),
        tok.space(padV) + artLead,
        tok.space(padH),
        tok.space(padV),
      ),
      child: wide
          ? Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: contentWidth),
                child: inner,
              ),
            )
          : inner,
    );

    if (masthead) {
      return _EntranceFade(
        child: _mastheadWrap(lead.widget, onPage ? null : decoration, bandBox, artLead),
      );
    }

    return _EntranceFade(
      child: wide
          // Same cap-AND-gutter as _page's capCenter. A Band is an inset panel,
          // so its OUTER edge has to land on the page's content edge — capping
          // alone put bands 24px wider than the sections above and below them
          // at any viewport under ~1250.
          ? Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: contentWidth + (kChromeHorizontalPadding * 2),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: kChromeHorizontalPadding,
                  ),
                  child: bandBox,
                ),
              ),
            )
          // NARROW: a FILLED band becomes an inset, rounded panel too (matching
          // wide) — a gutter margin lines its background up with the page's
          // content instead of bleeding to the screen edges. Transparent bands
          // (background:none) have no panel to inset, so they pass through.
          : (decoration != null
                ? Padding(
                    // Matches _page's narrow gutter exactly (see there for why
                    // this is the platform constant and not a density token).
                    padding: const EdgeInsets.symmetric(
                      horizontal: kChromeHorizontalPadding,
                    ),
                    child: bandBox,
                  )
                : bandBox),
    );
  }

  // EVENT-PAGE-PLAN §2 – THE PICTURE GIVES WAY BEFORE THE ANSWER DOES. A Bold
  // or photo masthead asks for 240–300 of bare picture above the banner's
  // words, and the banner now carries the answer buttons too. On a short
  // device that pushed "Going" below the first screen, so the picture shrinks
  // first: never under the quiet band's own 132, never over what the event
  // asked for, and only as tall as leaves ~540 for the words and the buttons.
  double _fitArtLead(BuildContext context, double asked) {
    const quiet = 132.0;
    if (asked <= quiet) return asked;
    final room = MediaQuery.sizeOf(context).height - 540;
    return math.max(quiet, math.min(asked, room));
  }

  // The drawing behind a masthead: the host's own picture when they chose one,
  // otherwise the composed hero artwork. Null when there is neither, which is
  // what sends _band back down its ordinary path.
  Widget? _mastheadArt(BuildContext context) {
    final scope = MotifScope.of(context);
    if (scope == null) return null;
    final cover = scope.cover;
    if (cover != null && cover.isNotEmpty) {
      // UX-AUDIT-4 M6: the host's picture is spoken as the event's title –
      // labelled from outside, because Image drops its own label when its
      // errorBuilder takes over.
      final title = scope.title?.trim() ?? '';
      // Tinted, zoomed about its point and, when the host turned it on,
      // drifting (COVER-PLAN §5).
      final picture = dressCover(
        Image(
          image: CachedNetworkImageProvider(cover),
          excludeFromSemantics: true,
          fit: BoxFit.cover,
          // The photo's point (`CoverFocus`): the same part of it on every
          // surface.
          alignment: scope.coverFocus ?? Alignment.center,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
        alignment: scope.coverFocus ?? Alignment.center,
        zoom: scope.coverZoom,
        tint: scope.coverTint,
        drift: scope.coverDrift,
      );
      if (title.isEmpty) return picture;
      return Semantics(
        container: true,
        image: true,
        label: title,
        child: picture,
      );
    }
    // The figure on its own, whole, when the motif has one (Sep 27 2026) –
    // not the composed hero, whose tile and cover-crop were the trouble.
    if (MotifFigure.any(scope.figures)) {
      return MotifFigure(figures: scope.figures!, tokens: t(context), motif: scope.motif);
    }
    final hero = scope.hero;
    if (hero == null || hero.isEmpty) return null;
    // MotifBackground already paints role names against these tokens and wraps
    // the result in IgnorePointer/ExcludeSemantics - the same painting the page
    // ground uses, so a masthead and the page behind it cannot drift.
    return MotifBackground(svg: hero, tokens: t(context), motif: scope.motif);
  }

  // The picture, then the band's own fill under the words, then the band.
  //
  // The band is passed in ALREADY BUILT: whatever it draws, it draws. This
  // wrapper only supplies what is behind it, which is why no template can lose
  // its own content to the merge.
  Widget _mastheadWrap(
    Widget lead,
    BoxDecoration? fill,
    Widget band,
    double artLead,
  ) {
    // WHERE THE COLOUR COMES IN: at a CLEAN EDGE, where the picture ends
    // (owner, Sep 27 2026: "the way the art in general blends with the other
    // stuff is terrible"). It used to ramp in from half way down the picture,
    // and a pale drawing or a dark photo dissolved into a saturated band is
    // mud – a brown or grey smear across the middle, with the bottom of the
    // picture eaten by it. The picture is now seen whole, and the band's own
    // fill starts where it stops.
    // Nothing at all when the banner sits on the page background.
    final fillBelow = fill == null
        ? null
        : Positioned(
            top: artLead,
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(child: DecoratedBox(decoration: fill)),
          );

    return Stack(
      children: [
        // THE ART FITS THE PICTURE'S OWN BOX ABOVE THE WORDS, not the whole
        // banner. Stretched over the words it hid its middle: a centred
        // figure sat behind the title with only its tip showing – a dark
        // triangle over "YOU'RE INVITED" (walk, Sep 22) – and a photo showed
        // its top strip. The marks it owes are on it (_coverPicture).
        if (artLead > 0) Positioned(top: 0, left: 0, right: 0, height: artLead, child: lead),
        if (fillBelow != null) fillBelow,
        // The one NON-positioned child, so the stack takes the band's own
        // height and the artwork can never push the words off the bottom.
        band,
      ],
    );
  }

  Color? _bandBackground(DesignTokens tok, String? bg) {
    switch (bg) {
      case 'surface':
        return tok.surface;
      case 'alt':
        return tok.surfaceAlt;
      case 'inset':
        return tok.surfaceInset;
      case 'accent':
        return tok.accent;
      case 'accent-soft':
        return tok.accentBand;
      case 'none':
      default:
        return null;
    }
  }

  // ==========================================================================
  // CONTAINER / SECTION / DIVIDER / SPACER
  // ==========================================================================

  Widget _container(BuildContext context) {
    final tok = t(context);
    // NOTE: no reading-measure cap here — a Container is a STRUCTURAL element
    // (often a dashboard column in a Flex), and capping it would collapse a
    // layout column to the measure. The cap lives on Section (a semantic form
    // group) instead; inputs inside a column still cap at the Section level.
    return Padding(
      padding: tok.pad(node['padding'] as String? ?? 'none'),
      child: _withBackground(tok, _contentColumn(context, _gappedChildren(context))),
    );
  }

  /// A SECTION'S OWN BACKGROUND (MANUAL-LIFECYCLE-AUDIT F93, Journeys 68–69).
  /// The block's style sheet offers Section and Container the Band's
  /// backgrounds, and the choice was saved and never painted: "Soft event
  /// colour" on a packing list drew it straight on the page. The same colours
  /// as a Band (`_bandBackground`), as a card – padded and rounded, since a
  /// section sits in the page's column rather than running edge to edge – with
  /// the on-accent words on the full event colour. Default and "none" draw
  /// nothing, as before.
  Widget _withBackground(DesignTokens tok, Widget child) {
    final bg = node['background'] as String?;
    final color = _bandBackground(tok, bg);
    if (color == null) return child;
    return Container(
      width: double.infinity,
      padding: tok.pad('normal'),
      decoration: BoxDecoration(color: color, borderRadius: tok.brFor('card')),
      child: bg == 'accent' ? SurfaceScope(onAccent: true, child: child) : child,
    );
  }

  Widget _section(BuildContext context) {
    final tok = t(context);
    final title = node['title'];
    final eyebrow = node['eyebrow']; // optional overline above the title
    // 'normal' (was 'relaxed'): section-to-section rhythm stacks on top of the
    // Page's own child gap, so the default bottom pad reads tighter than it is.
    final spacing = node['spacing'] as String? ?? 'normal';
    final insetSurface = const {'paper', 'accent'}.contains(node['treatment']);
    final on = (!insetSurface && SurfaceScope.of(context)) || node['background'] == 'accent';
    // WALK-LOG Journey 29: a section's tone and its own accent colour its
    // title, as they colour a Heading – "Where it is" set to Event colour kept
    // its plain title, and only the size took.
    final tone = node['tone'] as String?;
    final ownColor = tone == null && _parseHexColor(node['accent']) != null;
    final titleColor = ownColor ? tok.accentInk : tok.contentColor(tone, on);

    final content = _withBackground(tok, _measureCapIfInput(_contentColumn(context, [
        if (eyebrow != null)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('xtight')),
            child: _maybeEditableText(
              context,
              display: StateResolver.resolveString(
                eyebrow,
                state,
              ).toUpperCase(),
              style: tok.headingStyle(
                'overline',
                color: on ? tok.onAccent : tok.accentInk,
              ),
              expr: eyebrow,
              slot: 'eyebrow',
            ),
          ),
        if (title != null)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('snug')),
            child: Semantics(header: true, headingLevel: 2, child: _maybeEditableText(
              context,
              display: StateResolver.resolveString(title, state),
              // h3 (was h2): DISPLAY TYPE IS SCARCE — at h2 every section
              // title rendered near page-title scale, so pages read as a
              // column of shouts with no hierarchy. The page title (Heading
              // level 1-2) keeps the big display face; sections step down.
              // h3 is the DEFAULT, not a lock (owner, Sep 30 2026): the
              // host's "title_size" moves it a step either way, and the
              // doctrine keeps the model off it unless asked.
              style: tok.headingStyle(
                switch (node['title_size']) {
                  'sm' => 'h4',
                  'lg' => 'h2',
                  'xl' => 'h1',
                  _ => 'h3',
                },
                color: titleColor,
                family: tok.resolveNodeFont(node['font'], display: true),
              ),
              expr: title,
              slot: 'title',
            )),
          ),
        // UX-AUDIT M5: when this is the page's memories section and the
        // platform is the home, the drop sits directly under the section's own
        // opening words and above everything else the occasion keeps there —
        // the photographs are what the section is for.
        for (final child in _gappedChildren(
          context,
          insert: node[kHostsMemoryDrop] == true ? _memoryDrop(context) : null,
        ))
          title != null ? _TitledSectionScope(child: child) : child,
      ])));
    final treatment = node['treatment'];
    final accented = treatment == 'accent';
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space(spacing)),
      child: insetSurface ? Container(
        padding: tok.pad('normal'),
        decoration: BoxDecoration(
          color: accented
              ? Color.alphaBlend(tok.accent.withValues(alpha: tok.isDark ? 0.16 : 0.08), tok.surface)
              : tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: accented ? tok.accent.withValues(alpha: 0.48) : tok.border),
        ),
        child: SurfaceScope(onAccent: false, child: content),
      ) : content,
    );
  }

  Widget _divider(BuildContext context) {
    final tok = t(context);
    // 'tight' (was 'normal'): the divider's own margin stacks on the parent's
    // child gap, so 'normal' produced ~2x the intended pause — the dead air
    // inside cards that made sparse pages feel unfinished.
    final sp = tok.space(node['spacing'] as String? ?? 'tight');
    return Padding(
      padding: EdgeInsets.symmetric(vertical: sp),
      child: Divider(
        height: 1,
        thickness: 1,
        color: _hasOwnAccent ? tok.accent.withOpacity(0.55) : tok.hairline,
      ),
    );
  }

  Widget _spacer(BuildContext context) {
    final tok = t(context);
    return SizedBox(height: tok.space(node['size'] as String? ?? 'normal'));
  }

  bool _allCompactGridChildren(List<Map> children) {
    if (children.isEmpty) return false;
    for (final c in children) {
      final type = c['type'];
      // A child that explicitly spans multiple columns is a "big" cell — its
      // presence means the grid is an asymmetric layout, not a uniform KPI strip,
      // so fall back to the normal (collapse-to-1) default.
      if ((_optInt(c['span']) ?? 1) > 1) return false;
      if (type is! String || !_RenderNode._compactGridTypes.contains(type)) return false;
    }
    return true;
  }

  // Resolve a Grid's PHONE-viewport column count from its own props + children.
  // An explicit "mobile_columns" always wins. Otherwise the default is
  // content-aware: an all-compact grid (a KPI/metric strip) keeps up to 2 columns
  // on phones instead of stacking into lonely full-width cards; a grid that
  // carries text-bearing/general children still collapses to 1 (a wider default
  // would crush prose into vertical letter-strips — see NARROW-ROW GUARD).
  // Shared by _grid (actual layout) and _child (edit-mode reorder-arrow
  // direction) so the arrows always match what the eye sees.
  int _gridMobileCols(List<Map> children) {
    final cols = (_optInt(node['columns']) ?? 2).clamp(1, 12);
    final explicitMobile = _optInt(node['mobile_columns']);
    final compactDefault = _allCompactGridChildren(children)
        ? cols.clamp(1, 2)
        : (cols >= 4 ? 2 : 1);
    return (explicitMobile ?? compactDefault).clamp(1, 12);
  }

  // ==========================================================================
  // GRID REPEAT — data_source + template, laid out as CELLS
  // ==========================================================================
  // List already repeats a template, but a List row is ROW-shaped: full width,
  // one per line. There was no way to say "N composed cards, 2 across" — a
  // player board, a stat wall, a tile deck. Generators reached for the only
  // spelling that looked plausible, `data_source` on the Card (or on the Grid
  // with no template), and NOTHING renders that: one static copy painted, every
  // `$item` inside resolved to null, and every row button dispatched a null id.
  // Valid AST, dead app — the same failure the Carousel had before it grew a
  // data mode, and for the same reason.
  //
  // Returns null when the node declares no repeat, so the static-children path
  // below is untouched. ItemScopeValidator now rejects a data binding on a
  // non-repeating type at build time; this is the capability that makes that
  // rejection fair, and Grid is deliberately the ONLY layout container that
  // gains it — "List for rows, Grid for cells" is a rule a generator can hold,
  // where "any container might repeat" is not.
  List<Widget>? _gridRepeatCells(BuildContext context) {
    final template = node['template'];
    final ds = node['data_source'];
    if (template is! Map || ds == null) return null;

    final rows = _shapeRows(StateResolver.resolveList(ds, state));
    final iterator = node['iterator'] as String? ?? 'item';
    final cells = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      // Scalar rows are injected RAW, matching _list's buildRow: the resolver
      // handles a bare scalar root, and wrapping it as {'value': …} is what
      // used to render a plain string array as "{value: …}".
      final rowValue = rows[i] is Map
          ? Map<String, dynamic>.from(rows[i] as Map)
          : rows[i];
      final rowState = Map<String, dynamic>.from(state);
      rowState['\$item'] = rowValue;
      rowState['\$$iterator'] = rowValue;
      cells.add(
        _RenderNode(
          node: Map<String, dynamic>.from(template),
          state: rowState,
          onAction: onAction,
          onPickFile: onPickFile,
          onUploadAudio: onUploadAudio,
          onUploadVideo: onUploadVideo,
          onImportCsv: onImportCsv,
          onListMembers: onListMembers,
          onPlaceSearch: onPlaceSearch,
          ephemeral: ephemeral,
          path: '$path/$iterator[$i]',
        ),
      );
    }
    return cells;
  }

  Widget _grid(BuildContext context) {
    final tok = t(context);
    final wide = isWide(context);
    final template = node['template'];
    final repeatCells = _gridRepeatCells(context);
    final children = repeatCells != null
        ? <Map>[]
        : ((node['children'] as List?)?.whereType<Map>().toList() ?? []);

    if (repeatCells != null) {
      if (repeatCells.isEmpty) {
        if (_pendingSource(context, node['data_source'])) {
          return _skeletonRows(tok, rows: 2);
        }
        return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
      }
    } else if (children.isEmpty) {
      return const SizedBox.shrink();
    }

    final cols = (_optInt(node['columns']) ?? 2).clamp(1, 12);
    // Column-count heuristics read the CELL SHAPE. In repeat mode every cell is
    // the same template, so measure that one node rather than an empty list —
    // otherwise _allCompactGridChildren sees nothing and a grid of compact
    // tiles collapses to a single mobile column.
    final mobileCols = _gridMobileCols(
      repeatCells != null && template is Map ? <Map>[template] : children,
    );
    final activeCols = wide ? cols : mobileCols;
    final gap = tok.space(node['gap'] as String? ?? 'normal');

    return LayoutBuilder(
      builder: (context, constraints) {
        // Guard against an unbounded-width parent (horizontal scroll, an
        // unconstrained Row, etc.). Without this, maxWidth is Infinity and the
        // per-cell SizedBox below forces an infinite width and crashes layout.
        // Fall back to the screen width so the grid still lays out. (The Flex
        // builder uses the same guard.)
        final availWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width;

        final totalGap = gap * (activeCols - 1);
        final unit = (availWidth - totalGap) / activeCols;

        // A lone child with no explicit span should fill the grid, not sit in a
        // single 1/N cell. Subdividing a one-child grid into columns is never the
        // intent (e.g. a List dropped into a 12-col Grid would be crushed to 1/12
        // width — collapsing a MediaRow's text to one character per line).
        // NOT applied in repeat mode: a roster that happens to hold one player
        // must still lay that player out at cell width, or the board visibly
        // reflows the moment a second player is added.
        final loneFill = repeatCells == null && children.length == 1;

        // In repeat mode every cell shares the template's span.
        final count = repeatCells?.length ?? children.length;
        final cells = <Widget>[];
        for (var i = 0; i < count; i++) {
          final child = Map<String, dynamic>.from(
            repeatCells != null ? (template as Map) : children[i],
          );
          final span = ((_optInt(child['span'])) ?? (loneFill ? activeCols : 1))
              .clamp(1, activeCols);
          final w = unit * span + gap * (span - 1);
          cells.add(
            SizedBox(
              width: w,
              child: repeatCells != null
                  ? repeatCells[i]
                  : _child(context, children[i], i),
            ),
          );
        }

        return Wrap(spacing: gap, runSpacing: gap, children: cells);
      },
    );
  }

  Widget _flex(BuildContext context) {
    final tok = t(context);
    final direction = node['direction'] as String? ?? 'row';
    // Accept any common spelling for a vertical stack. Previously only the exact
    // string 'col' counted as a column, so "direction":"column" (the natural,
    // documented value the generator emits) silently fell through to a Row —
    // laying stacked content out horizontally and overflowing the viewport.
    final isRow =
        !(direction == 'col' ||
            direction == 'column' ||
            direction == 'vertical');
    final gap = tok.space(node['gap'] as String? ?? 'normal');
    final justify = Variants.justify(node['justify'] as String?);
    final crossAlign = Variants.crossAlign(node['align'] as String?);
    final wrap = node['wrap'] == true;
    // Horizontal scroll: a row that overflows scrolls sideways instead of
    // wrapping/clipping (timezone strips, hourly forecasts, chip rows, carousels).
    final scrollH = node['scroll'] == 'horizontal';

    // Responsive: a row may collapse to a column on phones via "stack_mobile".
    final collapse = node['stack_mobile'] == true && !isWide(context);
    final effectiveRow = isRow && !collapse;

    final childMaps =
        (node['children'] as List?)?.whereType<Map>().toList() ?? [];

    if (wrap && effectiveRow) {
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (var i = 0; i < childMaps.length; i++)
            _child(context, childMaps[i], i),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // NARROW-ROW GUARD: a bounded row whose width can't give each child a
        // readable share degrades pathologically — a flexed Text gets a ~10px
        // column and wraps ONE CHARACTER PER LINE, while natural-width atoms
        // overflow the row (the debug hazard stripe). When the available width
        // is below a minimum share per child, render the children as a column
        // instead. This is the renderer-side guarantee that a row never produces
        // vertical letter-strips, regardless of what the AST asked for —
        // typically a Flex row authored inside a narrow Grid rail (span ≤ 4).
        //
        // RENDER-PLAN part 2: a readable share is measured in TEXT, so it
        // grows with the device's font size. At iOS's 3.1x an "Add by name"
        // button alone is wider than a phone's card, and the field beside it
        // got less than nothing (carpool-crew, 44px over). Above 1x, each
        // child that carries words needs its share times the text scale;
        // icons and switches do not grow and do not count. At 1x nothing
        // changes, and this only ever stacks MORE rows, never fewer. A row of
        // nothing but controls is left to the toolbar Wrap below, which flows
        // them onto a second line instead.
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final wordy = childMaps.where((c) => !_RenderNode._glyphAtoms.contains(c['type'])).length;
        final allAtoms = childMaps.every((c) => _RenderNode._isIntrinsicAtom(c['type']));
        final stackNarrow =
            effectiveRow &&
            !scrollH &&
            constraints.maxWidth.isFinite &&
            childMaps.length >= 2 &&
            (constraints.maxWidth < _RenderNode._kMinRowShare * childMaps.length ||
                (scale > 1 && !allAtoms && wordy >= 2 && constraints.maxWidth < _RenderNode._kMinRowShare * scale * wordy));
        final rowNow = effectiveRow && !stackNarrow;

        // A horizontally-scrolling row is intrinsically-sized (children keep their
        // natural width and overflow scrolls), so treat it as unbounded width.
        final unbounded = scrollH
            ? true
            : rowNow
            ? !constraints.maxWidth.isFinite
            : !constraints.maxHeight.isFinite;

        final laid = <Widget>[];
        for (var i = 0; i < childMaps.length; i++) {
          final cm = Map<String, dynamic>.from(childMaps[i]);
          Widget w = _child(context, childMaps[i], i);
          if (cm['expanded'] == true) {
            w = unbounded ? Flexible(child: w) : Expanded(child: w);
          } else if (rowNow && !unbounded && !_RenderNode._isIntrinsicAtom(cm['type'])) {
            // Give every non-atom child a bounded width share of the row. This is
            // the key robustness guarantee: content/layout components are never
            // handed unbounded width (which crashes flex-using widgets like Select
            // and Table, or overflows long text). FlexFit.loose lets a child take
            // less than its share, so it still sizes to content when it fits.
            // Intrinsically-sized atoms (buttons, icons, chips, toggles…) are left
            // natural so justify/spacing in control rows is preserved.
            w = Flexible(fit: FlexFit.loose, child: w);
          }
          laid.add(w);
          if (i < childMaps.length - 1 && gap > 0) {
            laid.add(rowNow ? SizedBox(width: gap) : SizedBox(height: gap));
          }
        }

        // A pure control toolbar — every child an intrinsic atom (buttons / chips /
        // icons) — that's width-bounded should WRAP, not clip, when it can't fit on
        // one line. (This is the header "+ Add Transaction" overflow.) When it fits,
        // a single-run Wrap looks identical to a Row; when it doesn't, items flow to
        // a second line instead of showing the overflow stripe.
        if (rowNow &&
            !unbounded &&
            !scrollH &&
            childMaps.length >= 2 &&
            childMaps.every((c) => _RenderNode._isIntrinsicAtom(c['type']))) {
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            alignment: _RenderNode._wrapAlign(justify),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (var i = 0; i < childMaps.length; i++)
                _child(context, childMaps[i], i),
            ],
          );
        }

        if (rowNow) {
          final row = Row(
            mainAxisSize: (unbounded || scrollH)
                ? MainAxisSize.min
                : MainAxisSize.max,
            mainAxisAlignment: justify,
            crossAxisAlignment: crossAlign,
            children: laid,
          );
          return scrollH
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: _IntrinsicScope(child: IntrinsicWidth(child: row)),
                )
              : row;
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: crossAlign == CrossAxisAlignment.center
              ? CrossAxisAlignment.stretch
              : crossAlign,
          children: laid,
        );
      },
    );
  }

  // Width-hungry widgets (LinearProgressIndicator, Slider, Chart, Table) need a
  // finite width to lay out. If one ends up under an unbounded-width parent (a
  // horizontal scroll, an intrinsic-width ancestor, a row's measurement pass),
  // it would assert. This wraps such a widget so that, when the incoming width
  // is infinite, it falls back to the screen width instead of crashing. When the
  // width is already bounded (the normal case) the child is returned untouched
  // and simply fills the space it's given.
  Widget _finiteWidth(BuildContext context, Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite) return child;
        return SizedBox(width: MediaQuery.of(context).size.width, child: child);
      },
    );
  }

  // ==========================================================================
  // CARD
  // ==========================================================================

  // RENDER-PLAN — AN ICON AND A LABEL THAT CAN NEVER RUN OFF THE EDGE.
  //
  // Chips, pills, the ghost "Add…" pill and the owner's "Add your …" chip were
  // each a min-size Row, which cannot shrink: a long label (or any label at
  // Android's 2.0x font) in a narrow cell painted the overflow stripe and
  // clipped. A Wrap gives the label the cell's width, so it wraps inside its
  // pill, and a trailing × drops under it before anything is cut off. Unlike a
  // Flexible it is safe under an unbounded width (a horizontal strip) and
  // answers intrinsic queries, so it can sit anywhere a chip can.
  //
  // The gap is PADDING on each item, not the Wrap's `spacing`: RenderWrap
  // leaves spacing out of its intrinsic width, so a chip inside a horizontal
  // strip (IntrinsicWidth(Row)) was measured a few pixels too narrow and
  // overflowed by exactly its gaps.
  Widget _inlineRun(DesignTokens tok, List<Widget> children) {
    final gap = tok.space('xtight');
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 2,
      children: [
        for (var i = 0; i < children.length; i++)
          i == children.length - 1
              ? children[i]
              : Padding(padding: EdgeInsets.only(right: gap), child: children[i]),
      ],
    );
  }

  // RENDER-PLAN: does every WORD of [text] fit in [maxWidth] at this device's
  // text scale? True means the text can wrap between words and never break a
  // word apart, so no shrink guard is needed. An unbounded width always fits.
  bool _wordsFit(BuildContext context, String text, TextStyle style, double maxWidth) {
    if (!maxWidth.isFinite) return true;
    final scaler = MediaQuery.textScalerOf(context);
    for (final word in text.split(RegExp(r'\s+'))) {
      if (word.isEmpty) continue;
      final painter = TextPainter(
        text: TextSpan(text: word, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = painter.width;
      painter.dispose();
      if (w > maxWidth) return false;
    }
    return true;
  }

  // A Row that never throws "non-zero flex but unbounded width". Under an
  // unbounded-width parent (horizontal scroll, intrinsic-width ancestor), an
  // Expanded child is fatal — it aborts the whole Scaffold. _safeRow wraps in a
  // LayoutBuilder and, when width is unbounded, drops MainAxisSize to min and
  // replaces any Expanded children with Flexible (which tolerates unbounded).
  // Pass children already built; mark which should flex via [flexIndices].
  Widget _safeRow(
    List<Widget> children, {
    MainAxisAlignment mainAxisAlignment = MainAxisAlignment.start,
    CrossAxisAlignment crossAxisAlignment = CrossAxisAlignment.center,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final unbounded = !constraints.maxWidth.isFinite;
        // When unbounded, demote any Expanded to Flexible so flex children don't
        // demand infinite width.
        final kids = unbounded
            ? children
                  .map(
                    (w) => w is Expanded
                        ? Flexible(
                            flex: w.flex,
                            fit: FlexFit.loose,
                            child: w.child,
                          )
                        : w,
                  )
                  .toList()
            : children;
        return Row(
          mainAxisSize: unbounded ? MainAxisSize.min : MainAxisSize.max,
          mainAxisAlignment: mainAxisAlignment,
          crossAxisAlignment: crossAxisAlignment,
          children: kids,
        );
      },
    );
  }

  Widget _card(BuildContext context) {
    final tok = t(context);
    final variant = node['variant'] as String?;
    // A card paints its own surface, so it resets the on-accent context: an
    // 'accent' card keeps light text; every other variant (surface/elevated/
    // outlined/inset/ghost) is a light surface, so its text must be dark even
    // when the card sits inside an accent Band.
    final cardOnAccent = variant == 'accent' || variant == 'gradient';
    final card = Container(
      padding: tok.pad(node['padding'] as String? ?? 'relaxed'),
      decoration: Variants.cardDecoration(
        tok,
        variant,
        node['tone'] as String?,
      ),
      child: SurfaceScope(
        onAccent: cardOnAccent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: _gappedChildren(context),
        ),
      ),
    );

    // A Card with an action_id is a TAPPABLE surface (the "action tile" / entry
    // point pattern — e.g. variant:"tile"). Without this a Card carrying an
    // action_id renders but silently ignores taps. Ink-free _Pressable so it
    // works inside any container.
    final actionId = node['action_id'] as String?;
    final cardHasModal = _hasModalTrigger(node);
    Widget result = (actionId == null || actionId.isEmpty) && !cardHasModal
        ? card
        : _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#cardtap',
            onTap: () {
              _applyModalTriggers(node);
              if (actionId != null && actionId.isNotEmpty) {
                onAction?.call(
                  actionId,
                  _resolvePayload(node['action_payload']),
                );
              }
            },
            builder: (_, __) => card,
          );

    // READING MEASURE: a card that holds form inputs caps to a comfortable width
    // and centers, so fields don't stretch across a wide desktop frame. A no-op
    // on phones/half-screen (viewport already <= the measure). Reflowed grids of
    // cards are unaffected (their cells are already narrow).
    if (_containsInput(node)) {
      result = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kReadingMeasure),
          child: result,
        ),
      );
    }
    return result;
  }

  // True if this subtree contains a form input — used to cap a card to the
  // reading measure. Stops descending at a nested List/Table template (those
  // rows are their own layout context, not part of this card's form).
  bool _containsInput(dynamic node) {
    if (node is Map) {
      final ty = node['type'];
      if (ty is String && _RenderNode._inputComponentTypes.contains(ty)) return true;
      if (ty == 'List' || ty == 'Table') return false;
      for (final v in node.values) {
        if (_containsInput(v)) return true;
      }
      return false;
    }
    if (node is List) {
      for (final v in node) {
        if (_containsInput(v)) return true;
      }
    }
    return false;
  }

  // Cap an INPUT-BEARING content container (Section/Band/Container) to the
  // reading measure and LEFT-align it, so bare text fields and segmented controls
  // don't stretch the full width of a wide desktop frame (a yard-long "Player
  // name" field or a 1700px two-option toggle reads as amateur). Mirrors the rule
  // Card already applies to form cards, but left-aligned so the field sits under
  // its section title. No-op on phones (viewport already <= the measure) and on
  // input-free containers — so data Lists/Grids still fill the frame and reflow.
  // Align auto-shrink-wraps the (unbounded) column height, so no crash.
  Widget _measureCapIfInput(Widget content) {
    if (!_containsInput(node)) return content;
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kReadingMeasure),
        child: content,
      ),
    );
  }

  // ==========================================================================
  // CHILD RENDERING HELPERS
  // ==========================================================================

  // A vertical content column that stretches children to full width ONLY when
  // width is bounded. Under an unbounded-width parent (e.g. inside a horizontal
  // scroll or an intrinsic-width ancestor), CrossAxisAlignment.stretch would try
  // to fill infinite width and crash any LayoutBuilder/Row child ("size MISSING /
  // forces infinite width"). There we fall back to start alignment so layout
  // still resolves. This is the column analogue of the Grid/Flex width guards.
  // Interleave a default vertical gap between a container's children, so the
  // content containers (Page/Band/Section/Card/Container) space their stacks
  // WITHOUT the build LLM emitting a Spacer between every two nodes. The gap is
  // a `gap` token on the container (default "snug"); a real Spacer is only for
  // an intentional EXTRA gap.
  // SPACER-AWARE: no auto-gap is inserted next to an explicit Spacer node, so a
  // legacy build (or an occasional model-emitted Spacer) never double-spaces.
  List<Widget> _gappedChildren(BuildContext context, {Widget? insert}) {
    final nodes = (node['children'] as List?)?.whereType<Map>().toList() ?? [];
    if (insert == null && nodes.length < 2) return _children(context);
    final g = t(context).space(node['gap'] as String? ?? 'snug');
    // `insert` (UX-AUDIT M5, the platform's drop) goes after the leading run
    // of words, so a section's own introduction still introduces it.
    var at = 0;
    while (at < nodes.length && const {'Text', 'Heading', 'Overline'}.contains(nodes[at]['type'])) {
      at++;
    }
    final out = <Widget>[];
    for (var i = 0; i < nodes.length; i++) {
      if (insert != null && i == at) {
        if (out.isNotEmpty) out.add(SizedBox(height: g));
        out.add(insert);
      }
      final prevSpacer = i > 0 && nodes[i - 1]['type'] == 'Spacer';
      final thisSpacer = nodes[i]['type'] == 'Spacer';
      if (out.isNotEmpty && !prevSpacer && !thisSpacer) out.add(SizedBox(height: g));
      out.add(_child(context, nodes[i], i));
    }
    if (insert != null && at == nodes.length) {
      if (out.isNotEmpty) out.add(SizedBox(height: g));
      out.add(insert);
    }
    return out;
  }

  Widget _contentColumn(BuildContext context, List<Widget> kids) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bounded = constraints.maxWidth.isFinite;
        final col = Column(
          crossAxisAlignment: bounded
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: kids,
        );
        // A Column with CrossAxisAlignment.stretch only grows to its WIDEST child,
        // not to the available width — and during its measurement pass it hands
        // children an *unbounded* width. Descendant Rows (_safeRow/_flex/_grid all
        // use LayoutBuilder) then see maxWidth == Infinity, flip into their
        // "unbounded" branch (MainAxisSize.min + Expanded→Flexible(loose)), and
        // collapse to their minimum intrinsic width — e.g. a MediaRow's text column
        // wrapping one character per line. Pinning the column to the full available
        // width when bounded gives the whole subtree a tight, finite width so those
        // guards take the normal (bounded) path and fill the row as intended.
        return bounded
            ? SizedBox(width: constraints.maxWidth, child: col)
            : col;
      },
    );
  }

  // Human anchor text for a block: its first literal text-ish prop, used by
  // the add palette's Mimi tier to phrase an anchored evolve prompt
  // ("Below \"Weekly Scores\", add …"). Bindings are skipped — the model
  // anchors by VISIBLE content, never by internals.
  String _anchorTextFor(Map n) {
    for (final k in const ['title', 'label', 'heading', 'content', 'text']) {
      final v = n[k];
      if (v is String && v.isNotEmpty && !v.startsWith(r'$')) {
        return v.length > 48 ? v.substring(0, 48) : v;
      }
    }
    return '';
  }

  List<Widget> _children(BuildContext context,
      {void Function(String, dynamic)? onActionOverride}) {
    final children =
        (node['children'] as List?)?.whereType<Map>().toList() ?? [];
    final built = <Widget>[
      for (var i = 0; i < children.length; i++)
        _child(context, children[i], i, onActionOverride: onActionOverride),
    ];
    // EDIT-MODE "ADD BLOCK": a dashed append affordance at the end of every
    // container whose children are addressable. Fires 'add_into' with the
    // INSERTION path (this container's children + end index); the host
    // intercepts it and opens the palette. Never on chrome copies; index
    // counts only real (Map) children, matching the jsonPath convention in
    // _child.
    //
    // This used to be Page/Band/Section only, which meant a Card or a column
    // of a Grid could be styled, reordered and deleted but never added to —
    // the owner's only route into one was to ask Mimi for it. The server's
    // path grammar was always happy to address those children; the client
    // simply never offered the slot. Now it matches `_hostTypes`, so what
    // can RECEIVE a drag and what can be tapped-into are the same set.
    if (onNodeOp != null &&
        jsonPath != null &&
        !chrome &&
        _RenderNode._hostTypes.contains(node['type']) &&
        EditScope.of(context)) {
      built.add(
        _AddBlockButton(
          onTap: () => onNodeOp!(
            'add_into',
            [...jsonPath!, 'children', children.length],
            '${node['type']}',
            {'anchor': _anchorTextFor(node)},
          ),
        ),
      );
    }
    return built;
  }

  Widget _child(
    BuildContext context,
    Map childNode,
    int index, {
    void Function(String, dynamic)? onActionOverride,
    Map<String, dynamic>? stateOverride,
    bool readOnlyPreview = false,
    List<Object>? slotJsonPath,
    String? slotKey,
    int slotSiblings = 0,
  }) {
    final m = Map<String, dynamic>.from(childNode);
    final base = slotKey == null ? path : '$path/$slotKey';
    final childPath = m['id'] is String
        ? '$base/${m['id']}'
        : '$base/${m['type'] ?? 'node'}[$index]';

    // BLOCK + CONTAINER json path propagation: Page/Band children are the
    // top-level "blocks"; Grid/Section/Container/Card children are the
    // structural pieces inside them ("delete that card", "make this stat
    // red"). Interior leaves inside leaf COMPONENTS (a TextInput inside a
    // Form, a row inside a List template) still never grow chrome — their
    // parents aren't in the set — and styling an enclosing block covers them
    // via token-scope inheritance. Note: synthetic _child calls (wizard
    // steps, derived row nodes) run with a non-container parent and are
    // excluded by the same rule.
    // (See [_hostTypes] — Flex joined this set when the add slot and the drop
    // target were unified with it, which is what finally made the children of
    // a row editable.)
    List<Object>? childJsonPath;
    var childSiblings = 0;
    if (jsonPath != null &&
        onNodeOp != null &&
        _RenderNode._hostTypes.contains(node['type'])) {
      final kids = (node['children'] as List?)?.whereType<Map>().length ?? 0;
      if (index < kids) {
        childJsonPath = [...jsonPath!, 'children', index];
        childSiblings = kids;
      }
    }
    // COMPONENT-CONTRACT-PLAN §4: a block in a platform part's slot, whose
    // path the part hands in (…, "slots", <name>, i).
    if (slotJsonPath != null) {
      childJsonPath = slotJsonPath;
      childSiblings = slotSiblings;
    }

    // LAYOUT-AWARE OPS: does this parent lay its children out horizontally
    // AT THE CURRENT VIEWPORT? (A 2-col Grid stacks vertically on phones
    // when mobile_columns is 1 — the arrows must match what the eye sees.)
    var childHorizontal = false;
    var childInGrid = false;
    if (childJsonPath != null) {
      final t = node['type'];
      if (t == 'Grid') {
        childInGrid = true;
        final cols = (_optInt(node['columns']) ?? 2).clamp(1, 12);
        final gridKids =
            (node['children'] as List?)?.whereType<Map>().toList() ?? [];
        final mobileCols = _gridMobileCols(gridKids);
        childHorizontal = isWide(context) ? cols > 1 : mobileCols > 1;
      } else if (t == 'Flex') {
        final dir = node['direction'] as String? ?? 'row';
        childHorizontal = dir != 'column' && dir != 'col' && dir != 'vertical';
      }
    }

    // BREADCRUMB chain: this node joins the child's ancestor list iff it is
    // itself op-wrapped (same condition as the _BlockEditControls gate).
    var childAncestors = opAncestors;
    if (childJsonPath != null &&
        jsonPath != null &&
        jsonPath!.isNotEmpty &&
        _isNestedEditTarget(jsonPath!) &&
        !_RenderNode._opExcludedTypes.contains(node['type'])) {
      childAncestors = [
        ...opAncestors,
        MapEntry('${node['type'] ?? ''}', '${node['nid'] ?? path}'),
      ];
    }

    final rendered = _RenderNode(
      node: m,
      state: stateOverride ?? state,
      onAction: readOnlyPreview ? null : onActionOverride ?? onAction,
      onPickFile: readOnlyPreview ? null : onPickFile,
      onUploadAudio: readOnlyPreview ? null : onUploadAudio,
      onUploadVideo: readOnlyPreview ? null : onUploadVideo,
      onImportCsv: readOnlyPreview ? null : onImportCsv,
      onListMembers: onListMembers,
      onPlaceSearch: onPlaceSearch,
      ephemeral: ephemeral,
      path: childPath,
      onNodeOp: onNodeOp,
      jsonPath: childJsonPath,
      siblingCount: childSiblings,
      horizontalOps: childHorizontal,
      inGrid: childInGrid,
      opAncestors: childAncestors,
      onQuickEdit: onQuickEdit,
    );

    // UX-AUDIT-4 M6: the words a picture in this child is read out by when it
    // has none of its own – this container's (its title, heading or first
    // line), else the ones handed to this container. Only where the child
    // actually draws an Image, so a page without pictures pays nothing. An
    // InheritedWidget makes no render object, so a Flexible/Expanded the
    // child returns still reaches its Flex.
    if (!_hasImageInside(childNode)) return rendered;
    final here = _pictureWordsHere();
    return _PictureWords(
      words: here.isNotEmpty ? here : _PictureWords.of(context),
      child: rendered,
    );
  }

  Widget _unsupported(BuildContext context, String? type) {
    // Render nothing rather than an error chip so a stray node never breaks an
    // otherwise-good layout — but SAY SO. The old comment claimed "the
    // validator guarantees only known types reach here", which holds only if
    // ComponentTypeValidator's allowlist and this switch agree, and they have
    // drifted before (four types were admitted by the validator that nothing
    // here painted). Silently returning an empty box makes that drift
    // invisible at runtime: a whole section just isn't there and nothing
    // anywhere says why. One line of debug output turns it into a fact you can
    // grep for; CapabilityParityTest is the build-time half of the same guard.
    debugPrint(
      'AstRenderer: no branch for component type "$type" at $path – '
      'rendering nothing. Renderer/validator drift.',
    );
    // And tell the funnel, so drift on a real event is a fact on a chart and
    // not only a line in a console nobody is watching.
    RenderProblemScope.reportOf(
      context,
      RenderProblem(component: '${type ?? ''}', kind: 'unknown_type', error: '', path: path),
    );
    return const SizedBox.shrink();
  }
}

// The photo credit's top on a device, with words on the picture: below the
// row of round buttons that floats over the top of an event (38 tall, from 8).
const double _kCreditTopNarrow = 54;

// COVER-PLAN §4 – a cover size as a share of the screen's height (Full is as
// wide as the room allows; see _coverBoxSize).
const Map<String, double> _kCoverShare = {
  'small': 0.3,
  'medium': 0.45,
  'large': 0.6,
  'full': 0.75,
};
