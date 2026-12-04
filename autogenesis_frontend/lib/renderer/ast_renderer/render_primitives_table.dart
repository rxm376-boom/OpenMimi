part of '../ast_renderer.dart';

// Profile primitives, profile header, table.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _PrimitivesTableBuilders on _RenderNode {

  /// The owner's socials map from the merged state's $profile namespace.
  Map _ownerSocials() {
    final profile = state[r'$profile'];
    final owner = (profile is Map) ? profile['owner'] : null;
    return owner is Map ? owner : const {};
  }

  Widget _socialRow(BuildContext context) {
    final tok = t(context);
    final socials = _ownerSocials();
    final isOwner = StateResolver.resolveBool(r'$context.is_owner', state);

    final declared = node['fields'];
    final fields = (declared is List && declared.isNotEmpty)
        ? declared.map((e) => e.toString()).toList()
        : _RenderNode._socialLabels.keys.toList();

    final showLabels = node['show_labels'] != false;

    final children = <Widget>[];
    for (final f in fields) {
      if (!_RenderNode._socialLabels.containsKey(f)) continue;
      final handle = (socials[f] ?? '').toString().trim();
      if (handle.isNotEmpty) {
        children.add(_socialPill(context, tok, f, handle, showLabels));
      } else if (isOwner) {
        // NEEDING-ACTION variant — platform rule: the platform stat renders
        // first; only when absent does the input-requesting fallback appear,
        // and only to the person who can act on it.
        children.add(_socialAddChip(tok, f));
      }
    }

    if (children.isEmpty) return const SizedBox.shrink();

    return Wrap(
      spacing: tok.space('snug'),
      runSpacing: tok.space('xtight'),
      alignment: switch ((node['align'] ?? 'start').toString()) {
        'center' => WrapAlignment.center,
        'end' => WrapAlignment.end,
        _ => WrapAlignment.start,
      },
      children: children,
    );
  }

  Widget _socialPill(
    BuildContext context,
    DesignTokens tok,
    String field,
    String handle,
    bool showLabel,
  ) {
    final tone = _resolveTone(node, fallback: 'accent');
    final fg = tok.toneText(tone);

    return InkWell(
      borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
      onTap: () {
        final url = _RenderNode._socialUrl(field, handle);
        if (url != null) openExternalUrl(url);
      },
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('xtight'),
        ),
        decoration: BoxDecoration(
          color: tok.toneSoft(tone),
          borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_RenderNode._socialIcons[field], size: 14, color: fg),
            if (showLabel) ...[
              SizedBox(width: tok.space('xtight')),
              Text(
                '${_RenderNode._socialLabels[field]} · @$handle',
                style: tok.bodyStyle('sm', color: fg),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Owner-only "Add your …" chip — deep-links to profile settings via the
  // reserved __open_profile_settings__ intent (the host pushes the screen).
  Widget _socialAddChip(DesignTokens tok, String field) {
    return InkWell(
      borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
      onTap: () =>
          onAction?.call('__open_profile_settings__', {'field': field}),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('xtight'),
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
          border: Border.all(color: tok.textMuted.withOpacity(0.4)),
        ),
        child: _inlineRun(tok, [
          Icon(Icons.add, size: 14, color: tok.textMuted),
          Text(
            'Add your ${_RenderNode._socialLabels[field] ?? field}',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ]),
      ),
    );
  }

  Widget? _ownerFillGate(BuildContext context) {
    if (node['type'] == 'SocialRow') return null;
    // BRAND (owner, Sep 22 2026): the host's LOGO owns its empty state too –
    // its "Add your logo" tile uploads in place (see `_image`), which beats
    // sending the host to their profile to do the same thing there.
    if (node['type'] == 'Image' && _isOwnerLogoBinding(node['src'])) return null;

    final referenced = <String>{};
    var anyFilled = false;
    for (final v in node.values) {
      // Cheap pre-check: the regex only runs on props that can match, so
      // this gate costs ~nothing on the vast majority of nodes.
      if (v is! String || !v.contains(r'$profile.owner.')) continue;
      for (final m in _RenderNode._ownerFillToken.allMatches(v)) {
        final field = m.group(1)!;
        referenced.add(field);
        final val = StateResolver.resolveString(
          '\$profile.owner.$field',
          state,
        ).trim();
        if (val.isNotEmpty) anyFilled = true;
      }
    }

    if (referenced.isEmpty || anyFilled) return null;

    final isOwner = StateResolver.resolveBool(r'$context.is_owner', state);
    if (!isOwner) return const SizedBox.shrink();
    return _socialAddChip(t(context), referenced.first);
  }

  Widget _profileHeader(BuildContext context) {
    final tok = t(context);
    final wide = isWide(context);
    // COMPONENT-CONTRACT-PLAN §5: its seven layouts are its presets now – the
    // preset, else the older "layout", else the banner (`partPreset`).
    final layout = partPreset(node);

    String pick(dynamic expr, String ctxKey) {
      final v = StateResolver.resolveString(expr, state);
      return v.isNotEmpty ? v : StateResolver.resolveString(ctxKey, state);
    }

    final name = pick(node['name'], r'$context.owner_name');
    final avatar = pick(node['avatar'], r'$context.owner_avatar');
    final iconEmoji = StateResolver.resolveString(
      r'$context.owner_icon',
      state,
    );
    final tagline = StateResolver.resolveString(node['tagline'], state);
    final status = StateResolver.resolveString(node['status'], state);
    final bgImage = StateResolver.resolveString(
      node['background_image'],
      state,
    );
    // banner + poster render identity on an accent surface (gradient or
    // accent-washed image), so on-accent content colors apply to both.
    final onBand = layout == 'banner' || layout == 'poster';
    final kids = _gappedChildren(context);

    Widget avatarWidget(double radius) {
      if (avatar.isNotEmpty) {
        return CircleAvatar(
          radius: radius,
          backgroundColor: onBand ? Colors.white24 : tok.surfaceInset,
          backgroundImage: CachedNetworkImageProvider(avatar),
        );
      }
      if (iconEmoji.isNotEmpty) {
        return CircleAvatar(
          radius: radius,
          backgroundColor: onBand ? Colors.white24 : tok.accentBand,
          child: Text(iconEmoji, style: TextStyle(fontSize: radius)),
        );
      }
      final initial = name.isNotEmpty
          ? name.characters.first.toUpperCase()
          : '?';
      return CircleAvatar(
        radius: radius,
        backgroundColor: onBand ? Colors.white24 : tok.accentBand,
        child: Text(
          initial,
          style: TextStyle(
            fontSize: radius,
            fontWeight: FontWeight.bold,
            color: onBand ? tok.onAccent : tok.accentInk,
          ),
        ),
      );
    }

    // MOOD / STATUS — platform-owned, tap-to-set. When the viewer OWNS the
    // page and "status" binds an owner-writable $state key, the chip is a
    // one-tap mood picker (curated moods + free text), written through the
    // gated __owner_field_update__ path with a freshness stamp alongside
    // ("<key>_updated_at" → the "· 2h" suffix). Visitors see a plain chip;
    // an owner with no status set sees an inviting ghost chip instead of
    // nothing — the empty state IS the affordance.
    final statusKey = _stateOwnerKey(node['status']);
    final isPageOwner = StateResolver.resolveBool(r'$context.is_owner', state);
    final statusTappable = isPageOwner && statusKey != null && onAction != null;

    void openMoodPicker() {
      showAdaptiveSheet<void>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        showDragHandle: true,
        maxWidth: 420,
        builder: (ctx) => _MoodPickerSheet(
          tokens: tok,
          current: status,
          onPick: (value) {
            onAction?.call('__owner_field_update__', {
              'key': statusKey,
              'value': value ?? '',
            });
            onAction?.call('__owner_field_update__', {
              'key': '${statusKey}_updated_at',
              'value': value == null
                  ? ''
                  : DateTime.now().toUtc().toIso8601String(),
            });
          },
        ),
      );
    }

    Widget? statusChip() {
      if (status.isEmpty && !statusTappable) return null;

      final fresh = _relativeAgeLabel(
        StateResolver.resolveString('\$state.${statusKey}_updated_at', state),
      );

      final chip = Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('xtight'),
        ),
        decoration: BoxDecoration(
          color: onBand ? Colors.white.withOpacity(0.18) : tok.accentBand,
          borderRadius: BorderRadius.circular(999),
          border: status.isEmpty
              ? Border.all(
                  color: (onBand ? tok.onAccent : tok.accent).withOpacity(0.4),
                )
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                status.isEmpty ? '😊 Set a mood' : status,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: onBand ? tok.onAccent : tok.accentInk,
                ),
              ),
            ),
            if (status.isNotEmpty && fresh != null) ...[
              SizedBox(width: tok.space('xtight')),
              Text(
                '· $fresh',
                style: tok.bodyStyle(
                  'sm',
                  color: onBand ? tok.onAccentMuted : tok.textMuted,
                ),
              ),
            ],
            if (statusTappable) ...[
              SizedBox(width: tok.space('xtight')),
              Icon(
                status.isEmpty ? Icons.add_rounded : Icons.expand_more_rounded,
                size: 14,
                color: onBand ? tok.onAccentMuted : tok.textMuted,
              ),
            ],
          ],
        ),
      );

      if (!statusTappable) return chip;
      return InkWell(
        onTap: openMoodPicker,
        borderRadius: BorderRadius.circular(999),
        child: chip,
      );
    }

    final nameStyle = layout == 'compact'
        ? tok.bodyStyle(
            'md',
            weight: 'semibold',
            color: onBand ? tok.onAccent : null,
          )
        : tok.headingStyle(
            // h1 (was display2): a 48px name made the banner own a third of
            // the fold. h1 keeps the display face and stays the page's
            // biggest type now that section titles sit at h3.
            'h1',
            color: onBand ? tok.onAccent : null,
          );
    final taglineStyle = tok.bodyStyle(
      'md',
      color: onBand ? tok.onAccentMuted : tok.textMuted,
    );

    // The tagline is owner-authored PAGE content, so it's tap-to-editable when
    // the viewer owns the page in edit mode AND it's bound to an owner-writable
    // $state.<key> (the generator hoists the literal into one). name/avatar are
    // NOT editable here — they're the platform account identity ($context.*),
    // managed in account settings, not per page. When editable we show the slot
    // even if empty so the owner can add a tagline; visitors with no tagline see
    // nothing (the plain-Text fallback inside _maybeEditableText).
    final taglineEditable =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['tagline']) != null;

    // Hero name gets the two-tone wordmark fill on a NEUTRAL surface; on the
    // accent banner it stays solid onAccent (a gradient over a gradient clashes).
    Widget nameWidget(bool centered) {
      final t = Text(
        name,
        style: nameStyle,
        textAlign: centered ? TextAlign.center : TextAlign.start,
      );
      return onBand ? t : _gradientText(tok, t);
    }

    List<Widget> identityColumn({required bool centered}) => [
      nameWidget(centered),
      if (tagline.isNotEmpty || taglineEditable) ...[
        SizedBox(height: tok.space('xtight')),
        _maybeEditableText(
          context,
          display: tagline,
          style: taglineStyle,
          align: centered ? TextAlign.center : TextAlign.start,
          maxLines: 3,
          expr: node['tagline'],
          slot: 'tagline',
        ),
      ],
      if (statusChip() != null) ...[
        SizedBox(height: tok.space('snug')),
        statusChip()!,
      ],
    ];

    Widget header;
    switch (layout) {
      // POSTER — a tall hero: the owner's backdrop image (accent-washed for
      // guaranteed on-accent legibility, same trick as the banner) or the
      // two-tone gradient, with the identity anchored bottom-left.
      case 'poster':
        {
          final hasImg = bgImage.isNotEmpty && !_RenderNode._isSvgUrl(bgImage);
          final poster = _EntranceFade(
            child: Container(
              width: double.infinity,
              constraints: BoxConstraints(minHeight: wide ? 320 : 240),
              decoration: BoxDecoration(
                color: tok.accent,
                gradient: hasImg ? null : tok.accentGradient,
                borderRadius: tok.brFor('card'),
                image: hasImg
                    ? DecorationImage(
                        image: CachedNetworkImageProvider(bgImage),
                        fit: BoxFit.cover,
                        colorFilter: ColorFilter.mode(
                          tok.accent.withOpacity(0.55),
                          BlendMode.srcATop,
                        ),
                      )
                    : null,
              ),
              padding: EdgeInsets.all(tok.space(wide ? 'loose' : 'relaxed')),
              child: SurfaceScope(
                onAccent: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    avatarWidget(26),
                    SizedBox(height: tok.space('snug')),
                    ...identityColumn(centered: false),
                  ],
                ),
              ),
            ),
          );
          if (kids.isEmpty) return poster;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              poster,
              SizedBox(height: tok.space('relaxed')),
              ...kids,
            ],
          );
        }
      // POLAROID — the avatar (or backdrop) as a slightly-tilted white-framed
      // print with the name as its caption; tagline + mood below. The frame
      // stays white in dark mode on purpose — that's what a polaroid is.
      case 'polaroid':
        {
          final photo = avatar.isNotEmpty ? avatar : bgImage;
          final side = wide ? 220.0 : 170.0;
          final card = Transform.rotate(
            angle: -0.03,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(6),
                boxShadow: tok.elevation(2),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: side,
                    height: side,
                    child: photo.isNotEmpty && !_RenderNode._isSvgUrl(photo)
                        ? _netImage(
                            photo,
                            fit: BoxFit.cover,
                            placeholder: Container(color: tok.surfaceInset),
                            error: Container(color: tok.surfaceInset),
                          )
                        : Container(
                            color: tok.accentSoft,
                            child: Center(
                              child: Text(
                                iconEmoji.isNotEmpty
                                    ? iconEmoji
                                    : (name.isNotEmpty
                                          ? name.characters.first
                                                .toUpperCase()
                                          : '?'),
                                style: TextStyle(
                                  fontSize: side / 3,
                                  fontWeight: FontWeight.bold,
                                  color: tok.accentInk,
                                ),
                              ),
                            ),
                          ),
                  ),
                  SizedBox(height: tok.space('tight')),
                  Text(
                    name,
                    style: tok
                        .headingStyle('h3')
                        .copyWith(color: Colors.black87),
                  ),
                ],
              ),
            ),
          );
          header = Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              card,
              if (tagline.isNotEmpty ||
                  taglineEditable ||
                  statusChip() != null)
                SizedBox(height: tok.space('normal')),
              if (tagline.isNotEmpty || taglineEditable)
                _maybeEditableText(
                  context,
                  display: tagline,
                  style: taglineStyle,
                  align: TextAlign.center,
                  maxLines: 3,
                  expr: node['tagline'],
                  slot: 'tagline',
                ),
              if (statusChip() != null) ...[
                SizedBox(height: tok.space('snug')),
                statusChip()!,
              ],
            ],
          );
          break;
        }
      // MINIMAL — typographic: no avatar, no band, just the name (two-tone
      // wordmark), tagline and mood in generous whitespace.
      case 'minimal':
        header = Padding(
          padding: EdgeInsets.symmetric(vertical: tok.space('relaxed')),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: identityColumn(centered: true),
          ),
        );
        break;
      case 'compact':
        header = Row(
          children: [
            avatarWidget(18),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: Text(
                name,
                style: nameStyle,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (statusChip() != null) statusChip()!,
          ],
        );
        break;
      case 'centered':
        header = Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            avatarWidget(44),
            SizedBox(height: tok.space('snug')),
            ...identityColumn(centered: true),
          ],
        );
        break;
      case 'split':
        header = Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            avatarWidget(36),
            SizedBox(width: tok.space('normal')),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: identityColumn(centered: false),
              ),
            ),
          ],
        );
        break;
      default: // banner
        header = wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  avatarWidget(38),
                  SizedBox(width: tok.space('relaxed')),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: identityColumn(centered: false),
                    ),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  avatarWidget(40),
                  SizedBox(height: tok.space('snug')),
                  ...identityColumn(centered: true),
                ],
              );
    }

    final content = kids.isEmpty
        ? header
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              SizedBox(height: tok.space('relaxed')),
              ...kids,
            ],
          );

    if (!onBand) return content;

    // Banner: a full-width identity band — two-tone accent gradient, or the
    // owner's backdrop image washed toward the accent for legibility.
    BoxDecoration decoration;
    if (bgImage.isNotEmpty && !_RenderNode._isSvgUrl(bgImage)) {
      decoration = BoxDecoration(
        color: tok.accent,
        borderRadius: tok.brFor('card'),
        image: DecorationImage(
          image: CachedNetworkImageProvider(bgImage),
          fit: BoxFit.cover,
          colorFilter: ColorFilter.mode(
            tok.accent.withOpacity(0.55),
            BlendMode.srcATop,
          ),
        ),
      );
    } else {
      decoration = BoxDecoration(
        gradient: tok.accentGradient,
        borderRadius: tok.brFor('card'),
      );
    }

    return _EntranceFade(
      child: Container(
        width: double.infinity,
        decoration: decoration,
        padding: EdgeInsets.symmetric(
          // relaxed (was loose): with the h1 name the banner reads as a
          // header, not a hero poster eating the fold.
          vertical: tok.space('relaxed'),
          horizontal: tok.space(wide ? 'loose' : 'relaxed'),
        ),
        child: SurfaceScope(onAccent: true, child: content),
      ),
    );
  }

  Widget _table(BuildContext context) {
    final tok = t(context);
    final data = _shapeRows(
      StateResolver.resolveList(node['data_source'], state),
    );
    // Owner Edit-Mode curation: when data_source is a plain $state.<key> array
    // and the viewer is the owner in Edit Mode, the whole table becomes
    // editable — tap a cell to edit it, a ✕ per row deletes, and an "Add row"
    // appends — all durable owner-gated whole-array writes
    // (__owner_field_update__), exactly like ChipGroup/EditInline. No template
    // wiring, no edit_action_id required: any baked table is curatable.
    final ownerKey = _stateOwnerKey(node['data_source']);
    final ownerEdit =
        ownerKey != null &&
        EditScope.of(context) &&
        _hostViewer(state);
    if (data.isEmpty && !ownerEdit) {
      if (_pendingSource(context, node['data_source'])) {
        return _skeletonRows(t(context));
      }
      final e = _inlineEmpty(context, node['empty']);
      if (e != null) return e;
    }
    final staticCols =
        (node['columns'] as List?)?.whereType<Map>().toList() ?? [];
    // Dynamic columns: "columns_source" resolves a list of field definitions
    // (custom/user-defined fields) into columns. Each def carries key (or id),
    // header (or label), and optional type/editable/filterable/sortable. Custom
    // values live as flat record keys, so the existing cell resolver reads them
    // with no special handling — keeping the UI tree purely declarative.
    final dynCols = StateResolver.resolveList(node['columns_source'], state)
        .map<Map?>((f) {
          // A bare column NAME is the shape a model naturally produces
          // ("columns": ["Region", "Revenue"]). whereType<Map>() used to drop
          // every one of them, and with no static columns either the table
          // returned SizedBox.shrink() below — invisible, no empty state, no
          // clue anything was wrong. Treat the string as both key and header.
          if (f is String) {
            final k = f.trim();
            if (k.isEmpty) return null;
            return <String, dynamic>{
              'key': k,
              'header': k,
              'editable': node['fields_editable'] == true,
            };
          }
          if (f is! Map) return null;
          final k = (f['key'] ?? f['id'])?.toString();
          return <String, dynamic>{
            if (k != null) 'key': k,
            'header': f['header'] ?? f['label'] ?? k ?? '',
            if (f['type'] != null) 'type': f['type'],
            'editable':
                f['editable'] == true || node['fields_editable'] == true,
            if (f['filterable'] == true) 'filterable': true,
            if (f['sortable'] == true) 'sortable': true,
          };
        })
        .whereType<Map>()
        .where((c) => c['key'] != null)
        .toList();
    final columns = [...staticCols, ...dynCols];
    if (columns.isEmpty) {
      // No columns yet (dynamic ones haven't loaded, or none resolved) is a
      // legitimate empty state, not a reason to render nothing at all.
      final e = _inlineEmpty(context, node['empty']);
      if (e != null) return e;
      return const SizedBox.shrink();
    }
    final striped = node['variant'] == 'striped';

    // Sorting is a per-client view preference (ephemeral, never synced).
    // DEFAULT ON: every table is tap-to-sort unless the node opts out with
    // "sortable": false (a column can also opt out individually, or opt IN
    // on an otherwise non-sortable table). Interactivity is a renderer
    // guarantee, not a favor the generating model remembers to grant.
    final tableSortable = node['sortable'] != false;
    bool colSortable(Map c) =>
        c['key'] != null &&
        c['sortable'] != false &&
        (tableSortable || c['sortable'] == true);

    // Bulk selection, per-column filtering and inline edit are all per-client
    // view features (ephemeral, never synced — like sort).
    final selectable = node['selectable'] == true;
    final bulkActions =
        (node['bulk_actions'] as List?)?.whereType<Map>().toList() ?? const [];
    final editActionId = node['edit_action_id'] as String?;
    final tableFilterable = node['filterable'] == true;
    bool colFilterable(Map c) =>
        c['key'] != null && (tableFilterable || c['filterable'] == true);
    bool colEditable(Map c) =>
        editActionId != null && c['key'] != null && c['editable'] == true;
    final hasFilterRow = columns.any((c) => c is Map && colFilterable(c));

    final sortKey = ephemeral.get<String>('$path#sortKey', '');
    final sortAsc = ephemeral.get<bool>('$path#sortAsc', true);

    num? asNum(dynamic v) =>
        v is num ? v : (v is String ? num.tryParse(v) : null);
    int cmp(dynamic a, dynamic b) {
      final na = asNum(a);
      final nb = asNum(b);
      if (na != null && nb != null) return na.compareTo(nb); // numeric-aware
      if (a == null) return -1;
      if (b == null) return 1;
      return a.toString().toLowerCase().compareTo(b.toString().toLowerCase());
    }

    // Resolve a column key against a row. Dotted keys (e.g. "project.name"
    // from a join) walk nested maps, so joined columns sort correctly — not
    // just flat fields.
    dynamic cellValue(dynamic row, String key) {
      if (row is! Map) return null;
      if (!key.contains('.')) return row[key];
      dynamic cur = row;
      for (final part in key.split('.')) {
        if (cur is Map) {
          cur = cur[part];
        } else {
          return null;
        }
      }
      return cur;
    }

    String? rowId(dynamic row) =>
        row is Map && row['id'] != null ? row['id'].toString() : null;

    // --- Per-column filtering: substring match on the cell's displayed value.
    final filters = <String, String>{};
    for (final c in columns) {
      if (colFilterable(c)) {
        final v = ephemeral.get<String>('$path#filter/${c['key']}', '');
        if (v.isNotEmpty) filters[c['key'].toString()] = v;
      }
    }
    bool matchesFilters(dynamic row) {
      for (final e in filters.entries) {
        final cv = cellValue(row, e.key);
        if (!'${cv ?? ''}'.toLowerCase().contains(e.value.toLowerCase())) {
          return false;
        }
      }
      return true;
    }

    var rows = List<dynamic>.from(data).where(matchesFilters).toList();
    // Whole-table SEARCH ("searchable": true) — renderer-owned like sort: a
    // substring match across every field, no $local key, no derived filter.
    final tableSearch = node['searchable'] == true;
    if (tableSearch) {
      rows = _rowsMatchingQuery(rows, ephemeral.get<String>('$path#q', ''));
    }
    if (sortKey.isNotEmpty) {
      rows.sort((ra, rb) {
        final c = cmp(cellValue(ra, sortKey), cellValue(rb, sortKey));
        return sortAsc ? c : -c;
      });
    }
    // PAGINATION ("paginate": N) — slices AFTER filter + sort. Note that
    // total_row then sums the visible page; grand totals belong in a Stat
    // bound to an array_sum derived key.
    final perPage = _optInt(node['paginate']);
    var pageCount = 1;
    var page = 0;
    if (perPage != null && perPage > 0 && rows.length > perPage) {
      pageCount = (rows.length / perPage).ceil();
      page = ephemeral.get<int>('$path#pg', 0).clamp(0, pageCount - 1);
      rows = rows.sublist(
        page * perPage,
        math.min((page + 1) * perPage, rows.length),
      );
    }
    // In owner Edit Mode, show the raw array in order (skip filter/sort/
    // paginate) so each visible row maps 1:1 to its $state array index.
    if (ownerEdit) {
      rows = List<dynamic>.from(data);
      page = 0;
      pageCount = 1;
    }
    // OVERFLOW CAP — the same renderer-owned collapse a long List gets, so a
    // 200-row table doesn't bury the rest of the page. Suppressed when the
    // author declared "paginate" (their mechanism wins) and in owner Edit Mode
    // (the canvas shows everything it will publish). See _rowOverflowCap.
    final tableAutoCollapse = perPage == null && !ownerEdit;
    final tableOverflowing =
        tableAutoCollapse && rows.length > _RenderNode._rowOverflowCap + _RenderNode._overflowSlack;
    final tableExpanded =
        tableOverflowing && ephemeral.get<bool>('$path#more', false);
    final tableHidden = tableOverflowing && !tableExpanded
        ? rows.length - _RenderNode._rowOverflowCap
        : 0;
    if (tableHidden > 0) rows = rows.sublist(0, _RenderNode._rowOverflowCap);

    // --- Selection (set of row ids) + inline-edit cursor.
    final selected = ephemeral
        .get<List>('$path#sel', const [])
        .map((e) => '$e')
        .toSet();
    final visibleIds = rows.map(rowId).whereType<String>().toList();
    void setSelection(Set<String> next) =>
        ephemeral.set('$path#sel', next.toList());
    final editCell = ephemeral.get<String>('$path#editCell', '');
    String editToken(String id, String key) => '$id$key';
    const selWidth = 44.0;
    const editColWidth = 40.0;
    final showEditCol = ownerEdit;

    // A header right-aligns when its column does (numeric/typed/align:end), so
    // the header sits over its values.
    bool colAlignEnd(Map c) =>
        c['align'] == 'end' ||
        (c['type'] != null && c['type'] != 'text' && c['type'] != 'date');

    // Text columns (names/titles) need more room than numeric ones (short
    // counts), so weight their flex and minimum width higher: long names stay
    // on one line, number columns tighten up, and the table gets narrower so
    // there's less to scroll. "text" = no type or an explicit "text" type
    // (numeric/typed columns are the ones that right-align above).
    bool colIsText(Map c) =>
        c['type'] == null || c['type'] == 'text' || c['type'] == 'date';

    // A column can never be narrower than its own HEADER. Width used to be a
    // pure function of `type` — 132 for text, 56 for numeric — and the header
    // string was never measured anywhere. A numeric column therefore got 56px,
    // of which the sort control eats 41 (12+12 padding, 4 gap, 13 icon),
    // leaving 15px: exactly one glyph plus an ellipsis. A grid of five rated
    // topics rendered its headers as "E… H… E… E… I…" while the values under
    // them fit fine, because a body cell pays none of that chrome.
    //
    // Worse, the same type-only constants fed minTableWidth below, so the
    // horizontal-scroll escape hatch computed a floor far under what the table
    // actually needed and never fired — the columns just crushed instead.
    // Measuring the header fixes both: the floor is honest, so either the
    // columns fit or the table scrolls.
    final headerStyle = tok.bodyStyle('sm', weight: 'bold', color: tok.textMuted);
    final textScaler = MediaQuery.textScalerOf(context);
    final headerWidthCache = <String, double>{};
    double measuredHeaderWidth(Map c) {
      final label = StateResolver.resolveString(c['header'], state);
      if (label.isEmpty) return 0;
      return headerWidthCache.putIfAbsent(label, () {
        final tp = TextPainter(
          text: TextSpan(text: label, style: headerStyle),
          maxLines: 1,
          textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
          textScaler: textScaler,
        )..layout();
        return tp.width;
      });
    }

    // Chrome the label competes with inside a sortable header cell.
    final headerChrome =
        tok.space('snug') * 2 + tok.space('xtight') + 13.0;

    double colMinWidth(Map c) {
      final floor = colIsText(c) ? 132.0 : 56.0;
      final needed =
          measuredHeaderWidth(c) + (colSortable(c) ? headerChrome : tok.space('snug') * 2);
      // Cap the header's claim so one very long header can't monopolize a wide
      // table; past this the label ellipsizes as before, which is the right
      // trade for a genuinely long string.
      return math.max(floor, math.min(needed, 220.0));
    }

    // Flex is PROPORTIONAL TO THE MINIMUM, not a flat 2-vs-1. A Row of
    // Expanded children divides by flex alone, so fixed weights could still
    // hand a column less than its own minimum even inside the scroll view
    // sized to minTableWidth — the horizontal scroll would appear and the
    // headers would STILL be clipped. Weighting by the minimum makes
    // "everything gets exactly its minimum" the limiting case at
    // avail == minTableWidth, and every extra pixel is shared out from there.
    // Text columns keep their edge because their floor (132) is higher.
    int colFlex(Map c) => colMinWidth(c).round();

    Widget headerCell(Map c) {
      final alignEnd = colAlignEnd(c);
      final txt = Text(
        StateResolver.resolveString(c['header'], state),
        style: tok.bodyStyle('sm', weight: 'bold', color: tok.textMuted),
        overflow: TextOverflow.ellipsis,
      );
      if (!colSortable(c)) {
        return Align(
          alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
          child: Padding(
            padding: tok.padSymmetric(h: 'snug', v: 'tight'),
            child: txt,
          ),
        );
      }
      final key = c['key'].toString();
      final active = sortKey == key;
      return Align(
        alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
        child: InkWell(
          onTap: () {
            if (sortKey == key) {
              ephemeral.set('$path#sortAsc', !sortAsc);
            } else {
              ephemeral.set('$path#sortKey', key);
              ephemeral.set('$path#sortAsc', true);
            }
          },
          child: Padding(
            padding: tok.padSymmetric(h: 'snug', v: 'tight'),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: txt),
                SizedBox(width: tok.space('xtight')),
                Icon(
                  active
                      ? (sortAsc ? Icons.arrow_upward : Icons.arrow_downward)
                      : Icons.unfold_more,
                  size: 13,
                  color: active ? tok.accentInk : tok.textFaint,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Numeric columns that should be summed in the footer.
    bool colSums(Map c) =>
        c['total'] == true ||
        (c['type'] is String && c['type'] != 'text' && c['type'] != 'percent');
    final hasTotalRow =
        node['total_row'] == true && columns.any((c) => c is Map && colSums(c));

    final allVisibleSelected =
        visibleIds.isNotEmpty && visibleIds.every(selected.contains);

    // A usable minimum width for the whole table: the select/edit gutters plus
    // each column's own minimum — which is now the larger of its type floor and
    // its MEASURED header (see colMinWidth). Below this the table scrolls
    // horizontally instead of crushing every column to a sliver (see
    // _scrollableTable). Because colFlex is proportional to the same minimum,
    // hitting this floor gives every column exactly the width its header needs.
    final minTableWidth =
        (selectable ? selWidth : 0.0) +
        (showEditCol ? editColWidth : 0.0) +
        columns.fold<double>(0.0, (sum, c) => sum + colMinWidth(c));

    final tableWidget = _scrollableTable(
      context,
      minTableWidth,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Bulk action bar — only while something is selected.
          if (selectable && bulkActions.isNotEmpty && selected.isNotEmpty)
            Container(
              margin: EdgeInsets.only(bottom: tok.space('tight')),
              padding: tok.padSymmetric(h: 'snug', v: 'tight'),
              decoration: BoxDecoration(
                color: tok.accentSoft,
                borderRadius: tok.brFor('control'),
              ),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: tok.space('tight'),
                runSpacing: tok.space('xtight'),
                children: [
                  Text(
                    '${selected.length} selected',
                    style: tok.bodyStyle(
                      'sm',
                      weight: 'bold',
                      color: tok.accentInk,
                    ),
                  ),
                  // PAIR THE GATE WITH THE GUARD, here too. A bulk action
                  // could carry host_only on its action and had no way to be
                  // hidden, so every viewer saw "Delete (3 selected)" and the
                  // server refused it - the exact UX that rule exists to
                  // prevent. Same fix the row actions[] entries already got.
                  for (final ba in bulkActions)
                    if (_RenderNode.nodeVisible(context, ba, state) && _ownOnlyAllowed(ba))
                      _bulkActionButton(
                        context,
                        ba,
                        selected,
                        () => setSelection({}),
                      ),
                  TextButton(
                    onPressed: () => setSelection({}),
                    child: Text(
                      'Clear',
                      style: tok.bodyStyle('sm', color: tok.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: tok.border),
              borderRadius: tok.brFor('card'),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: tok.surfaceInset,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(tok.radiusFor('card')),
                    ),
                  ),
                  child: _safeRow([
                    if (selectable)
                      SizedBox(
                        width: selWidth,
                        child: Center(
                          child: Checkbox(
                            value: allVisibleSelected,
                            fillColor: mimiCheckboxTheme(tokens: tok).fillColor,
                            checkColor: mimiCheckboxTheme(tokens: tok).checkColor?.resolve(const {}),
                            side: mimiCheckboxTheme(tokens: tok).side,
                            onChanged: visibleIds.isEmpty
                                ? null
                                : (_) {
                                    if (allVisibleSelected) {
                                      setSelection(
                                        selected.difference(visibleIds.toSet()),
                                      );
                                    } else {
                                      setSelection({
                                        ...selected,
                                        ...visibleIds,
                                      });
                                    }
                                  },
                          ),
                        ),
                      ),
                    for (final c in columns)
                      Expanded(flex: colFlex(c), child: headerCell(c)),
                    if (showEditCol) const SizedBox(width: editColWidth),
                  ]),
                ),
                // Per-column filter row.
                if (hasFilterRow)
                  Container(
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: tok.hairline)),
                    ),
                    child: _safeRow([
                      if (selectable) const SizedBox(width: selWidth),
                      for (final c in columns)
                        Expanded(
                          flex: colFlex(c),
                          child: Padding(
                            padding: tok.padSymmetric(h: 'xtight', v: 'xtight'),
                            child: colFilterable(c)
                                ? _ColumnFilterField(
                                    key: ValueKey('$path#ff/${c['key']}'),
                                    initial: ephemeral.get<String>(
                                      '$path#filter/${c['key']}',
                                      '',
                                    ),
                                    style: tok.bodyStyle('sm'),
                                    onChanged: (v) => ephemeral.set(
                                      '$path#filter/${c['key']}',
                                      v,
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                    ]),
                  ),
                for (var i = 0; i < rows.length; i++)
                  Builder(
                    builder: (context) {
                      final row = rows[i];
                      final id = rowId(row);
                      final rowState = Map<String, dynamic>.from(state);
                      // Scalar rows raw, same as List's buildRow — see the note
                      // there. A Table over a plain string array showed
                      // "{value: …}" in every cell.
                      rowState['\$item'] = row is Map
                          ? Map<String, dynamic>.from(row as Map)
                          : row;
                      final rowAction = node['row_action_id'] as String?;
                      final isSelected = id != null && selected.contains(id);
                      final rowContent = _safeRow([
                        if (selectable)
                          SizedBox(
                            width: selWidth,
                            child: Center(
                              child: Checkbox(
                                value: isSelected,
                                fillColor: mimiCheckboxTheme(tokens: tok).fillColor,
                                checkColor: mimiCheckboxTheme(tokens: tok).checkColor?.resolve(const {}),
                                side: mimiCheckboxTheme(tokens: tok).side,
                                onChanged: id == null
                                    ? null
                                    : (_) {
                                        final next = {...selected};
                                        isSelected
                                            ? next.remove(id)
                                            : next.add(id);
                                        setSelection(next);
                                      },
                              ),
                            ),
                          ),
                        for (final c in columns)
                          Expanded(
                            flex: colFlex(c),
                            child: Builder(
                              builder: (context) {
                                final key = c['key']?.toString() ?? '';
                                // Owner-editing a DATE column opens a calendar
                                // (not a text field); the pick is stored ISO and
                                // rendered friendly by _tableCell.
                                if (ownerEdit && c['type'] == 'date') {
                                  final raw0 = StateResolver.resolve(
                                    '\$item.$key',
                                    rowState,
                                  );
                                  return InkWell(
                                    onTap: () async {
                                      final now = DateTime.now();
                                      final picked = await showDatePicker(
                                        context: context,
                                        useRootNavigator: _ModalScope.useRootNavigator(context),
                                        initialDate:
                                            DateTime.tryParse(
                                              '${raw0 ?? ''}',
                                            ) ??
                                            now,
                                        firstDate: DateTime(now.year - 5),
                                        lastDate: DateTime(now.year + 10),
                                      );
                                      if (picked != null) {
                                        _writeRowField(
                                          ownerKey!,
                                          i,
                                          key,
                                          picked.toIso8601String(),
                                        );
                                      }
                                    },
                                    child: _tableCell(context, c, raw0),
                                  );
                                }
                                final canEdit = ownerEdit || colEditable(c);
                                final cellTok = ownerEdit
                                    ? 'oe$i|$key'
                                    : (id == null ? '' : editToken(id, key));
                                final isEditing =
                                    canEdit &&
                                    cellTok.isNotEmpty &&
                                    editCell == cellTok;
                                return _editableCell(
                                  context,
                                  c,
                                  rowState,
                                  canEdit && cellTok.isNotEmpty,
                                  isEditing,
                                  () =>
                                      ephemeral.set('$path#editCell', cellTok),
                                  (v) {
                                    ephemeral.set('$path#editCell', '');
                                    if (ownerEdit) {
                                      final typ = c['type'];
                                      dynamic out = v;
                                      if (typ == 'number' ||
                                          typ == 'currency' ||
                                          typ == 'percent') {
                                        final n = num.tryParse(v.trim());
                                        if (n != null) out = n;
                                      }
                                      _writeRowField(ownerKey!, i, key, out);
                                    } else if (editActionId != null &&
                                        id != null) {
                                      onAction?.call(editActionId, {
                                        'id': id,
                                        'field': key,
                                        'value': v,
                                      });
                                    }
                                  },
                                  () => ephemeral.set('$path#editCell', ''),
                                );
                              },
                            ),
                          ),
                        if (showEditCol)
                          SizedBox(
                            width: editColWidth,
                            child: Center(
                              child: _Pressable(
                                ephemeral: ephemeral,
                                pathKey: '$path#del$i',
                                onTap: () => _rowDelete(ownerKey!, i),
                                builder: (_, __) => Icon(
                                  Icons.close,
                                  size: 15,
                                  color: tok.toneInk('danger'),
                                ),
                              ),
                            ),
                          ),
                      ]);
                      return _HoverRow(
                        baseColor: isSelected
                            ? tok.accentSoft
                            : (striped && i.isOdd ? tok.surfaceAlt : null),
                        hoverColor: tok.surfaceInset,
                        // Row drill-down: tapping a row fires row_action_id with
                        // the full record (open a detail screen, etc.).
                        child: rowAction == null
                            ? rowContent
                            : InkWell(
                                onTap: () => onAction?.call(
                                  rowAction,
                                  row is Map ? row : {'value': row},
                                ),
                                child: rowContent,
                              ),
                      );
                    },
                  ),
                if (hasTotalRow)
                  Container(
                    decoration: BoxDecoration(
                      color: tok.surfaceInset,
                      border: Border(top: BorderSide(color: tok.border)),
                      borderRadius: BorderRadius.vertical(
                        bottom: Radius.circular(tok.radiusFor('card')),
                      ),
                    ),
                    child: _safeRow([
                      if (selectable) const SizedBox(width: selWidth),
                      for (var ci = 0; ci < columns.length; ci++)
                        Expanded(
                          flex: colFlex(columns[ci]),
                          child: _tableFooterCell(
                            context,
                            columns[ci],
                            ci,
                            colSums(columns[ci]),
                            rows,
                            cellValue,
                            asNum,
                          ),
                        ),
                      if (showEditCol) const SizedBox(width: editColWidth),
                    ]),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    // Owner Edit-Mode "Add row": appends a blank row (shaped like the existing
    // rows, fresh id) via the durable whole-array write.
    final addRowBtn = ownerEdit
        ? Padding(
            padding: EdgeInsets.only(top: tok.space('tight')),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _Pressable(
                ephemeral: ephemeral,
                pathKey: '$path#addrow',
                onTap: () => _rowAdd(ownerKey!),
                builder: (_, __) => Container(
                  padding: tok.padSymmetric(h: 'snug', v: 'tight'),
                  decoration: BoxDecoration(
                    color: tok.accentSoft,
                    borderRadius: tok.brFor('control'),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 16, color: tok.accentInk),
                      SizedBox(width: tok.space('xtight')),
                      Text(
                        'Add row',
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
            ),
          )
        : null;

    if (!tableSearch &&
        pageCount <= 1 &&
        addRowBtn == null &&
        !tableOverflowing) {
      return tableWidget;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tableSearch) ...[
          _searchBox(tok),
          SizedBox(height: tok.space('tight')),
        ],
        tableWidget,
        if (tableOverflowing) ...[
          SizedBox(height: tok.space('tight')),
          _overflowToggle(tok, tableHidden, tableExpanded),
        ],
        if (pageCount > 1) ...[
          SizedBox(height: tok.space('tight')),
          _pagerBar(tok, page, pageCount),
        ],
        if (addRowBtn != null) addRowBtn,
      ],
    );
  }
}
