part of '../ast_renderer.dart';

// Tabs and navigation, and the shared helpers after them.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _NavigationBuilders on _RenderNode {

  // Wrap a Table in a horizontal scroll when the viewport is narrower than the
  // table's usable minimum width (phones). Instead of squeezing every column to
  // a sliver — which wraps cell text one letter per line — keep a readable
  // minimum width and let the user swipe sideways. Wide enough → fill as before.
  // Giving the table a FIXED width here (not unbounded) keeps the inner
  // Expanded columns laying out correctly inside the scroll view.
  Widget _scrollableTable(BuildContext context, double minWidth, Widget table) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final avail = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width;
        if (avail < minWidth) {
          return _EdgeFadeHScroll(
            child: SizedBox(width: minWidth, child: table),
          );
        }
        return SizedBox(width: avail, child: table);
      },
    );
  }

  // A bulk-action button: fires action_id with {ids:[...]} for the current
  // selection, optionally behind a confirm dialog, then clears the selection.
  Widget _bulkActionButton(
    BuildContext context,
    Map ba,
    Set<String> selected,
    VoidCallback afterFire,
  ) {
    final tok = t(context);
    final label = StateResolver.resolveString(ba['label'], state);
    final actionId = ba['action_id'] as String?;
    final tone = ba['tone'] as String?;
    final confirm = ba['confirm'];
    void fire() {
      if (actionId != null) {
        onAction?.call(actionId, {'ids': selected.toList()});
      }
      afterFire();
    }

    return FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: tone != null ? tok.toneColor(tone) : tok.accent,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: actionId == null
          ? null
          : () {
              if (confirm != null) {
                _showConfirm(context, confirm, fire);
              } else {
                fire();
              }
            },
      child: Text(
        label.isEmpty ? 'Apply' : label,
        style: tok.bodyStyle('sm', color: tone != null ? tok.onTone(tone) : tok.onAccent),
      ),
    );
  }

  // A table cell that is read-only, or — when editable — tap-to-edit inline.
  // Committing fires the table's edit_action_id with {id, field, value}.
  Widget _editableCell(
    BuildContext context,
    Map col,
    Map<String, dynamic> rowState,
    bool editable,
    bool isEditing,
    VoidCallback onBeginEdit,
    void Function(String) onCommit,
    VoidCallback onCancelEdit,
  ) {
    final raw = StateResolver.resolve('\$item.${col['key']}', rowState);
    if (!editable) return _tableCell(context, col, raw);
    if (isEditing) {
      final tok = t(context);
      return Padding(
        padding: tok.padSymmetric(h: 'xtight', v: 'xtight'),
        child: _InlineCellEditor(
          initial: raw == null ? '' : '$raw',
          style: tok.bodyStyle('sm'),
          onSubmit: onCommit,
          onCancel: onCancelEdit,
        ),
      );
    }
    return InkWell(onTap: onBeginEdit, child: _tableCell(context, col, raw));
  }

  // EditInline: a value shown as text that becomes an inline editor on tap.
  // The generalized "click to rename" primitive — usable for titles, detail-
  // screen fields, anywhere editing-in-place beats a permanent input. Commits
  // fire action_id with the merged payload + {value} (and {field} if given).
  // Shares the same editor widget as Table inline edit.
  Widget _editInline(BuildContext context) {
    final tok = t(context);
    final raw = StateResolver.resolve(node['value'], state);
    final actionId = node['action_id'] as String?;
    final field = node['field'] as String?;
    final multiline = node['multiline'] == true;
    final variant = node['variant'] as String?;
    final placeholder = StateResolver.resolveString(node['placeholder'], state);
    // GRACE for a known legacy-action bug: an EditInline action that wrote the
    // whole {value: ...} payload map into state (instead of .value). Unwrap
    // nested single-"value" maps so the display AND the edit prefill show the
    // real text, never "{value: ...}". Generation-side this is mechanically
    // repaired now; this keeps already-stored pages readable.
    dynamic unwrapped = raw;
    while (unwrapped is Map &&
        unwrapped.length == 1 &&
        unwrapped.containsKey('value')) {
      unwrapped = unwrapped['value'];
    }
    final display = unwrapped == null ? '' : '$unwrapped';

    // A heading variant (h1..h4/overline) styles like a Heading; otherwise it
    // reads as body text at the requested size.
    // ON A BAND (EVENT-PAGE-PLAN §3): every shell opens on an accent Band
    // whose title and pitch are EditInlines, and they were the only words in
    // it drawn in the page's ink instead of the band's – dark on the accent
    // while the date beside them turned light. The same measured on-accent
    // ramp every Text and Heading on a band already reads (SurfaceScope).
    final onBand = SurfaceScope.of(context);
    // "display" and "heading" are older spellings 100+ templates carry for an
    // event's name. No heading role has those names, so they fell to the
    // default step (h3, 20 points) – a section's size for the event's name.
    // They read as the nearest steps now (owner, Oct 1 2026): "display" the
    // biggest title (h1), "heading" one below it (h2). [titleStepOf] in the
    // style sheet reads them the same way.
    final role = switch (variant) {
      'display' => 'h1',
      'heading' => 'h2',
      _ => variant,
    };
    // WALK-LOG Journey 29: THE STYLE SHEET'S PICKS, DRAWN. The sheet offers
    // tone, accent and font for every block, and the event's name (an
    // EditInline) took none of them – the tick showed, the draft held
    // `tone: accent`, and the words stayed as they were, on a band and over
    // a photo alike. The Heading's rule: its own accent colours the words, a
    // tone reads the band's ramp, nothing picked keeps the ink it had.
    final tone = node['tone'] as String?;
    final ownColor = tone == null && _parseHexColor(node['accent']) != null;
    final picked = ownColor ? tok.accentInk : (tone != null ? tok.contentColor(tone, onBand) : null);
    final family = tok.resolveNodeFont(node['font'], display: role != null);
    final baseStyle = role != null
        ? tok.headingStyle(role, family: family)
        : tok.bodyStyle(node['size'] as String? ?? 'md', color: tok.textStrong, weight: node['weight'] as String?, family: family);
    final style = picked != null
        ? baseStyle.copyWith(color: picked)
        : (onBand ? baseStyle.copyWith(color: tok.onAccent) : baseStyle);
    final faint = onBand ? tok.onAccentFaint : tok.textFaint;

    // RENDER-PLAN part 3: a heading-variant EditInline is a page's title
    // (potluck's "Friendsgiving"), and at iOS's 3.1x its one word broke
    // mid-word. The same fit as Heading: its real width, or the screen bound
    // inside a horizontal strip.
    final shown = display.isEmpty ? placeholder : display;
    // ALIGN (Sep 23 2026): a centred hero's title and pitch are EditInlines,
    // and a centred column stretches them – so without their own align they
    // read left beside a centred label and date.
    final alignProp = node['align'] as String?;
    final textAlign = Variants.textAlign(alignProp);
    final rowAlign = switch (alignProp) {
      'center' => MainAxisAlignment.center,
      'right' || 'end' => MainAxisAlignment.end,
      _ => MainAxisAlignment.start,
    };
    final inStrip = _IntrinsicScope.of(context);
    Widget fit(Widget t) => variant == null
        ? t
        : WordFit(text: shown, style: style, screenBound: inStrip, gutter: 96, child: t);

    // CRUD-PLAN §7.1: a HOST can fix the event's words without entering edit
    // mode — correcting your own event's copy is running it, not restructuring
    // it, and co-hosts cannot enter edit mode at all. Everyone else reads plain
    // published text (no pencil, not tappable) — the clean visitor view.
    final inEditMode = EditScope.of(context);
    if (!inEditMode && !_hostViewer(state)) {
      // A PLACEHOLDER IS THE EDITOR'S, NEVER THE GUEST'S (walk, Journeys
      // 11–12): an empty line read "Add the address…" in faint type to every
      // guest. With a template's sample facts now cleared on a real event,
      // an empty line is common – it draws nothing until the host fills it.
      if (display.isEmpty) return const SizedBox.shrink();
      return fit(Text(
        shown,
        textAlign: textAlign,
        style: display.isEmpty ? style.copyWith(color: faint) : style,
      ));
    }

    // No action wired → degrade to a plain (non-editable) label.
    if (actionId == null) {
      return fit(Text(shown, textAlign: textAlign, style: style));
    }

    final editing = ephemeral.get<bool>('$path#editing', false);
    if (editing) {
      return _InlineCellEditor(
        initial: display,
        style: style,
        multiline: multiline,
        onSubmit: (v) {
          ephemeral.set('$path#editing', false);
          // 'payload' is EditInline's documented prop; 'action_payload' is the
          // universal spelling every other action-bearing component uses, and
          // models reach for it here constantly (build 424 authored it and the
          // id silently never arrived). Honor both — authored intent over
          // prop-name trivia.
          final base =
              _resolvePayload(node['payload'] ?? node['action_payload']);
          final payload = <String, dynamic>{
            if (base is Map) ...base.cast<String, dynamic>(),
            // A SCALAR authored payload is the row id by convention — promote
            // it to {"id": ...} exactly like StatusToggle/StatusButton do.
            // It used to be silently dropped here, the only merged-payload
            // component that discarded it.
            if (base != null && base is! Map) 'id': base,
            if (field != null) 'field': field,
            'value': v,
          };
          onAction?.call(actionId, payload);
        },
        onCancel: () => ephemeral.set('$path#editing', false),
      );
    }

    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#editinline',
      onTap: () => ephemeral.set('$path#editing', true),
      builder: (pressed, hovered) => Row(
        // Aligned like the text around it: a start-aligned title keeps its
        // content-width row; a centred one spans the column and sits centred.
        mainAxisSize: alignProp == null ? MainAxisSize.min : MainAxisSize.max,
        mainAxisAlignment: rowAlign,
        children: [
          Flexible(
            child: fit(Text(
              shown,
              textAlign: textAlign,
              style: display.isEmpty
                  ? style.copyWith(color: faint)
                  : style,
            )),
          ),
          SizedBox(width: tok.space('xtight')),
          // Quieter on the normal page than in the editor: the host is
          // reading their event here, and the words should not look like a
          // form.
          Opacity(
            opacity: hovered ? 0.9 : (inEditMode ? 0.4 : 0.22),
            child: Icon(Icons.edit_outlined, size: 13, color: faint),
          ),
        ],
      ),
    );
  }

  // CustomFields: renders a labelled editor per user-defined field definition
  // and persists each change through the set-field action ({id, field, value}).
  // This is how user-defined fields stay declarative: the field DEFINITIONS are
  // ordinary state (a list authors add to with collection_insert), the VALUES
  // are flat record keys, and this component just walks the definitions —
  // exactly like List/Kanban/Calendar walk their data. Reads:
  //   fields | data_source — the field definitions [{key|id, label, type, options?}]
  //   values   — the record map whose values to show (e.g. $item or $state.current)
  //   record_id — id of the record being edited (sent in the action payload)
  //   action_id — a *_set_field action
  Widget _customFields(BuildContext context) {
    final tok = t(context);
    final defs = StateResolver.resolveList(
      node['fields'] ?? node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (defs.isEmpty) return const SizedBox.shrink();
    final actionId = node['action_id'] as String?;
    final recordId = StateResolver.resolve(node['record_id'], state);
    final valuesRaw = StateResolver.resolve(node['values'], state);
    final values = valuesRaw is Map ? valuesRaw : const {};

    void commit(String key, dynamic value) {
      if (actionId == null) return;
      onAction?.call(actionId, {'id': recordId, 'field': key, 'value': value});
    }

    Widget editorFor(Map def, String key, dynamic current) {
      final type = (def['type'] ?? 'text').toString();
      switch (type) {
        case 'toggle':
        case 'boolean':
          final on = current == true || '$current' == 'true';
          return Align(
            alignment: Alignment.centerLeft,
            child: Switch(value: on, onChanged: (v) => commit(key, v)),
          );
        case 'select':
          final opts = (def['options'] as List?) ?? const [];
          return Wrap(
            spacing: tok.space('xtight'),
            runSpacing: tok.space('xtight'),
            children: [
              for (final o in opts)
                Builder(
                  builder: (_) {
                    final val = o is Map ? o['value'] : o;
                    final label = o is Map ? (o['label'] ?? o['value']) : o;
                    return ChoiceChip(
                      label: Text('$label', style: tok.bodyStyle('sm')),
                      selected: '$current' == '$val',
                      onSelected: (_) => commit(key, val),
                    );
                  },
                ),
            ],
          );
        default: // text | number | date — a committed-on-blur inline editor
          return _InlineCellEditor(
            key: ValueKey('$path#cf/$key/${recordId ?? ''}'),
            initial: current == null ? '' : '$current',
            style: tok.bodyStyle('md'),
            autofocus: false,
            multiline: def['multiline'] == true,
            onSubmit: (v) =>
                commit(key, type == 'number' ? (num.tryParse(v) ?? v) : v),
            onCancel: () {},
          );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final def in defs)
          Builder(
            builder: (context) {
              final key = (def['key'] ?? def['id'])?.toString() ?? '';
              if (key.isEmpty) return const SizedBox.shrink();
              final label = StateResolver.resolveString(
                def['label'] ?? def['header'] ?? key,
                state,
              );
              return Padding(
                padding: EdgeInsets.only(bottom: tok.space('snug')),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'medium',
                        color: tok.textMuted,
                      ),
                    ),
                    SizedBox(height: tok.space('xtight')),
                    editorFor(def, key, values[key]),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  // Footer cell: a right-aligned sum for numeric columns, "Total" in the first
  // column, blank elsewhere. Reuses the column's type to format the sum.
  Widget _tableFooterCell(
    BuildContext context,
    Map col,
    int index,
    bool sums,
    List<dynamic> rows,
    dynamic Function(dynamic, String) cellValue,
    num? Function(dynamic) asNum,
  ) {
    final tok = t(context);
    final key = (col['key'] ?? '').toString();
    String text = '';
    var alignEnd = false;

    if (sums && key.isNotEmpty) {
      alignEnd = true;
      final total = rows.fold<num>(
        0,
        (s, r) => s + (asNum(cellValue(r, key)) ?? 0),
      );
      switch (col['type']) {
        case 'currency':
          text = '\$${total.toStringAsFixed(2)}';
          break;
        default:
          text = total % 1 == 0
              ? total.toInt().toString()
              : total.toStringAsFixed(1);
      }
    } else if (index == 0) {
      text = 'Total';
    }

    return Padding(
      padding: tok.padSymmetric(h: 'snug', v: 'tight'),
      child: Text(
        text,
        textAlign: alignEnd ? TextAlign.end : TextAlign.start,
        style: tok.bodyStyle('sm', weight: 'bold'),
      ),
    );
  }

  // A table cell formatted by the column's "type":
  //   text (default) | currency | percent | delta
  // delta/percent tint green (>=0) / red (<0). "align":"end" right-aligns
  // (good for numbers). Conditional tone via the resolved value's sign.
  Widget _tableCell(BuildContext context, Map col, dynamic raw) {
    final tok = t(context);
    final type = col['type'] as String? ?? 'text';
    final alignEnd =
        col['align'] == 'end' ||
        (type != 'text' && type != 'badge' && type != 'date');
    // Conditional tone: a "tone_map" (value→tone) and/or numeric thresholds
    // ("good_above"/"bad_below") color the cell — the BI "conditional format".
    final tone = _cellTone(col, raw);

    // Badge: render the value as a colored status/priority pill.
    if (type == 'badge') {
      final bt = tone ?? 'neutral';
      return Padding(
        padding: tok.padSymmetric(h: 'snug', v: 'tight'),
        child: Align(
          alignment: alignEnd ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            padding: tok.padSymmetric(h: 'tight', v: 'xtight'),
            decoration: BoxDecoration(
              color: tok.toneSoft(bt),
              borderRadius: tok.brFor('pill'),
            ),
            child: Text(
              raw == null ? '' : '$raw',
              // Keep a status pill on ONE line in a narrow column — otherwise it
              // wraps character-by-character ("pen/din/g"). Ellipsis if too wide.
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle(
                'sm',
                weight: 'semibold',
                color: tok.toneText(bt),
              ),
            ),
          ),
        ),
      );
    }

    String text;
    Color? color;
    final n = raw is num
        ? raw
        : num.tryParse('$raw'.replaceAll(RegExp(r'[^0-9.\-]'), ''));

    switch (type) {
      case 'currency':
        text = n != null ? '\$${n.toStringAsFixed(2)}' : '$raw';
        break;
      case 'percent':
        text = n != null
            ? '${n >= 0 ? '+' : ''}${n.toStringAsFixed(1)}%'
            : '$raw';
        if (n != null) color = tok.toneText(n >= 0 ? 'success' : 'danger');
        break;
      case 'delta':
        text = n != null ? '${n >= 0 ? '▲ ' : '▼ '}${n.abs()}' : '$raw';
        if (n != null) color = tok.toneText(n >= 0 ? 'success' : 'danger');
        break;
      case 'date':
        // ISO date → friendly "Mon d, yyyy". Non-ISO (e.g. a coarse "Mar 2026")
        // or blank falls back to the raw string. Year 2000 is the time-only
        // sentinel, shown raw.
        final dt = DateTime.tryParse('$raw');
        if (dt != null && dt.year != 2000) {
          const mon = [
            'Jan',
            'Feb',
            'Mar',
            'Apr',
            'May',
            'Jun',
            'Jul',
            'Aug',
            'Sep',
            'Oct',
            'Nov',
            'Dec',
          ];
          text = '${mon[dt.month - 1]} ${dt.day}, ${dt.year}';
        } else {
          text = raw == null ? '' : '$raw';
        }
        break;
      default:
        text = raw == null ? '' : '$raw';
    }

    // Explicit conditional tone wins over the sign-based default.
    if (tone != null) color = tok.toneText(tone);

    return Padding(
      padding: tok.padSymmetric(h: 'snug', v: 'tight'),
      child: Text(
        text,
        textAlign: alignEnd ? TextAlign.end : TextAlign.start,
        style: tok.bodyStyle('sm', color: color),
      ),
    );
  }

  // Conditional-format tone for a cell: a column "tone_map" maps a value to a
  // tone (success/danger/warning/info/neutral); numeric "good_above"/"bad_below"
  // thresholds tint by magnitude. Returns null when no rule applies.
  String? _cellTone(Map col, dynamic raw) {
    final tm = col['tone_map'];
    if (tm is Map) {
      final hit = tm['$raw'] ?? tm[raw];
      if (hit is String) return hit;
    }
    final n = raw is num ? raw : num.tryParse('$raw');
    if (n != null) {
      final above = _optDouble(col['good_above']);
      final below = _optDouble(col['bad_below']);
      if (above != null && n >= above) return 'success';
      if (below != null && n < below) return 'danger';
    }
    return null;
  }

  // StatRow: the dashboard KPI strip as one node — a list of {label, value,
  // tone?, icon?, trend?} expands into a responsive Grid of StatCards. Composes
  // existing components, so it inherits the theme and StatCard's styling; the
  // author just declares the metrics instead of hand-laying a Grid + N cards.
  Widget _statRow(BuildContext context) {
    final items = StateResolver.resolveList(
      node['items'],
      state,
    ).whereType<Map>().toList();
    if (items.isEmpty) return const SizedBox.shrink();

    final perRow = items.length < 4 ? items.length : 4;
    // StatRow is THE compact KPI strip — it must stay a STRIP, never collapse to
    // a vertical stack of full-width cards on phones (the whole point is an
    // at-a-glance comparison). Keep it multi-up on mobile: 2–3 stats stay N-up;
    // 4 stats fold to 2×2 (4-up is too tight on a phone). Using columns=perRow
    // with a 1-col span per card (rather than columns:12 + span) makes the mobile
    // count honest — a span would otherwise clamp to mobile_columns and re-stack.
    final mobilePerRow = perRow <= 3 ? perRow : 2;

    final grid = <String, dynamic>{
      'type': 'Grid',
      'columns': perRow,
      'mobile_columns': mobilePerRow,
      'gap': node['gap'] ?? 'normal',
      'children': [
        for (final it in items)
          <String, dynamic>{
            'type': 'StatCard',
            'title': it['label'] ?? it['title'] ?? '',
            if (it['value'] != null) 'value': it['value'],
            // Forward inline-count props so the StatCard counts a list itself
            // (no per-tile array_count derived key).
            if (it['source'] != null) 'source': it['source'],
            if (it['from'] != null) 'from': it['from'],
            if (it['where'] != null) 'where': it['where'],
            if (it['sum'] != null) 'sum': it['sum'],
            if (it['tone'] != null) 'tone': it['tone'],
            if (it['icon'] != null) 'icon': it['icon'],
            if (it['trend'] != null) 'trend': it['trend'],
            if (it['variant'] != null) 'variant': it['variant'],
          },
      ],
    };

    return _RenderNode(
      node: grid,
      state: state,
      onAction: onAction,
      onPickFile: onPickFile,
      onUploadAudio: onUploadAudio,
      onUploadVideo: onUploadVideo,
      onImportCsv: onImportCsv,
      onListMembers: onListMembers,
      onPlaceSearch: onPlaceSearch,
      ephemeral: ephemeral,
      path: '$path/statrow',
    );
  }

  // StatCluster: the whole dashboard KPI header as ONE card. A responsive row of
  // FLAT stat cells (label + value, with the SAME inline source/where/sum
  // counting StatCard does) separated by hairline dividers, plus an OPTIONAL
  // trailing gauge. On wide the cells sit side-by-side with vertical dividers and
  // the gauge to the right; on narrow the cells wrap 2-up and the gauge drops
  // below its own divider. Replaces the Grid-of-StatCards + separate Gauge Card
  // pattern that scattered KPIs into loose tiles (and stacked them full-width on
  // phones). The cluster owns the card surface, so the cells never nest a card.
  Widget _statCluster(BuildContext context) {
    final tok = t(context);
    final wide = isWide(context);
    final stats = StateResolver.resolveList(node['stats'], state)
        .whereType<Map>()
        .toList();
    final gaugeSpec = node['gauge'] is Map ? node['gauge'] as Map : null;
    if (stats.isEmpty && gaugeSpec == null) return const SizedBox.shrink();

    final title = StateResolver.resolveString(node['title'], state);

    // One flat KPI cell — no own decoration; the cluster card is the surface.
    // A full superset of StatCard: an optional leading icon, inline
    // source/where/sum counting, an optional caption for context, a trend delta,
    // and an optional per-stat sparkline.
    Widget cell(Map it) {
      final tone = it['tone'] as String?;
      // Same chip normalization as StatCard: brand chip unless semantic.
      final accentTone = _RenderNode._semanticTones.contains(tone) ? tone! : 'accent';
      final icon = StateResolver.resolveString(it['icon'], state);
      final label =
          StateResolver.resolveString(it['label'] ?? it['title'], state);
      // INLINE COUNT: mirror StatCard — count/sum a `source` list right here when
      // no literal/bound value is given, so a cell needs no per-stat derived key.
      final srcCount = it['value'] == null ? _statSource(it) : null;
      final raw = srcCount ?? StateResolver.resolve(it['value'], state);
      final valueText = srcCount != null
          ? _fmtStatNum(srcCount)
          : (raw is List
                ? '${raw.length}'
                : (raw is Map
                      ? '${raw.length}'
                      : StateResolver.resolveString(it['value'], state)));
      final caption = StateResolver.resolveString(it['caption'], state);
      final trend = StateResolver.resolveString(it['trend'], state);
      return Column(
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
          // One-line shrink guard — a KPI label must never wrap
          // letter-by-letter when the cell gets narrow (see StatCard).
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              label.toUpperCase(),
              maxLines: 1,
              softWrap: false,
              style: tok.headingStyle('overline', color: tok.textMuted),
            ),
          ),
          SizedBox(height: tok.space('tight')),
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
          if (caption.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              caption,
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ],
          if (trend.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              trend,
              style: tok.bodyStyle(
                'sm',
                weight: 'semibold',
                color: tok.toneText(it['trend_tone'] as String? ?? 'neutral'),
              ),
            ),
          ],
          ..._statSparkline(context, accentTone, sparkExpr: it['sparkline']),
        ],
      );
    }

    // The gauge reuses the real Gauge builder (editable slots, tone, unit) via a
    // synthesized node — no duplicated gauge internals.
    Widget gauge(double size) {
      final g = Map<String, dynamic>.from(gaugeSpec!);
      g['type'] = 'Gauge';
      g['size'] = g['size'] ?? size;
      return _RenderNode(
        node: g,
        state: state,
        onAction: onAction,
        onPickFile: onPickFile,
        onUploadAudio: onUploadAudio,
        onUploadVideo: onUploadVideo,
        onImportCsv: onImportCsv,
        onListMembers: onListMembers,
        onPlaceSearch: onPlaceSearch,
        ephemeral: ephemeral,
        path: '$path/gauge',
      );
    }

    // Stats as a horizontal STRIP: cells spread across the width, split by
    // hairline vertical dividers. The wide (full-band) form and the no-gauge
    // narrow fallback.
    Widget statStrip() {
      final row = <Widget>[];
      for (var i = 0; i < stats.length; i++) {
        row.add(Expanded(child: cell(stats[i])));
        if (i != stats.length - 1) {
          row.add(Padding(
            padding: EdgeInsets.symmetric(horizontal: tok.space('normal')),
            child: VerticalDivider(width: 1, thickness: 1, color: tok.hairline),
          ));
        }
      }
      return IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: row),
      );
    }

    // Stats stacked as a vertical LIST split by hairlines — the compact form
    // that sits BESIDE the gauge on phones (no 2-up orphan, short height).
    Widget statList() {
      final kids = <Widget>[];
      for (var i = 0; i < stats.length; i++) {
        if (i > 0) {
          kids.add(Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            child: Divider(height: 1, thickness: 1, color: tok.hairline),
          ));
        }
        kids.add(cell(stats[i]));
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: kids,
      );
    }

    Widget body;
    if (gaugeSpec != null && stats.isNotEmpty) {
      // The gauge is the hero. Wide: stats strip fills the band, gauge trails
      // right. Narrow: gauge LEADS and the stats stack beside it — using the
      // horizontal room instead of dropping four full-width blocks down the
      // screen (and never orphaning an odd stat in a 2-up grid).
      body = IntrinsicHeight(
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: statStrip()),
                  SizedBox(width: tok.space('loose')),
                  gauge(124),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // RENDER-PLAN: the gauge carries its own label, which grows
                  // with the text size; on a small phone it outgrew its 96px.
                  // It keeps its 96px slot and scales down inside it only when
                  // it is bigger, rather than pushing the row over.
                  SizedBox(
                    width: 96,
                    child: FittedBox(fit: BoxFit.scaleDown, child: gauge(96)),
                  ),
                  SizedBox(width: tok.space('relaxed')),
                  Expanded(child: statList()),
                ],
              ),
      );
    } else if (stats.isNotEmpty) {
      // No gauge: strip on wide, 2-up wrap on narrow.
      body = wide
          ? statStrip()
          : LayoutBuilder(
              builder: (ctx, c) {
                final gap = tok.space('relaxed');
                final cellW =
                    stats.length == 1 ? c.maxWidth : (c.maxWidth - gap) / 2;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final it in stats)
                      SizedBox(width: cellW, child: cell(it)),
                  ],
                );
              },
            );
    } else {
      // Gauge only.
      body = Center(child: gauge(wide ? 140 : 124));
    }

    return Container(
      padding: tok.pad('relaxed'),
      decoration: Variants.cardDecoration(
        tok,
        node['variant'] as String? ?? 'surface',
        null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title.isNotEmpty) ...[
            Text(
              title.toUpperCase(),
              style: tok.headingStyle('overline', color: tok.textMuted),
            ),
            SizedBox(height: tok.space('normal')),
          ],
          body,
        ],
      ),
    );
  }

  // DetailView: the canonical record-detail screen as one node — optional back
  // breadcrumb + eyebrow + heading + a KeyValue of fields + an actions row. The
  // bound "record" is injected as $record (and $item) so fields/actions resolve
  // against it. Replaces the breadcrumbs+heading+KeyValue+buttons people hand-lay
  // on every drill-down.
  Widget _detailView(BuildContext context) {
    final tok = t(context);
    final recordRaw = StateResolver.resolve(node['record'], state);
    final record = recordRaw is Map
        ? Map<String, dynamic>.from(recordRaw)
        : <String, dynamic>{};
    final rowState = Map<String, dynamic>.from(state)
      ..['\$record'] = record
      ..['\$item'] = record;

    final title = StateResolver.resolveString(node['title'], state);
    final eyebrow = StateResolver.resolveString(node['eyebrow'], state);
    final fields = (node['fields'] as List?)?.whereType<Map>().toList() ?? [];
    final actions = (node['actions'] as List?)?.whereType<Map>().toList() ?? [];
    // DetailView builds a TWO-item breadcrumb (back crumb + current title), so
    // unlike PageHeader's single crumb the back link here is not the last item
    // and _breadcrumbs does wire it up. Left as-is.
    final back = node['back'];
    Widget render(Map<String, dynamic> n) => _RenderNode(
      node: n,
      state: rowState,
      onAction: onAction,
      onPickFile: onPickFile,
      onUploadAudio: onUploadAudio,
      onUploadVideo: onUploadVideo,
      onImportCsv: onImportCsv,
      onListMembers: onListMembers,
      onPlaceSearch: onPlaceSearch,
      ephemeral: ephemeral,
      path: '$path/dv',
    );

    final kids = <Widget>[];

    if (back is Map) {
      kids.add(
        render({
          'type': 'Breadcrumbs',
          'items': [
            {'label': back['label'] ?? 'Back', 'action_id': back['action_id']},
            {'label': title.isEmpty ? 'Detail' : title},
          ],
        }),
      );
      kids.add(SizedBox(height: tok.space('snug')));
    }
    if (eyebrow.isNotEmpty) {
      kids.add(
        render({'type': 'Overline', 'content': eyebrow, 'tone': 'muted'}),
      );
    }
    if (title.isNotEmpty) {
      kids.add(render({'type': 'Heading', 'level': 1, 'content': title}));
      kids.add(SizedBox(height: tok.space('normal')));
    }
    if (fields.isNotEmpty) {
      kids.add(
        render({
          'type': 'KeyValue',
          'items': [
            for (final f in fields)
              {
                'label': f['label'] ?? f['key'] ?? '',
                'value': f['value'] ?? '\$record.${f['key']}',
              },
          ],
        }),
      );
    }
    if (actions.isNotEmpty) {
      kids.add(SizedBox(height: tok.space('normal')));
      kids.add(
        Wrap(
          spacing: tok.space('snug'),
          runSpacing: tok.space('tight'),
          children: [
            for (final a in actions)
              render({
                'type': 'Button',
                'label': a['label'] ?? 'Action',
                if (a['action_id'] != null) 'action_id': a['action_id'],
                if (a['action_payload'] != null)
                  'action_payload': a['action_payload'],
                // Forward the zero-plumbing modal triggers so a DetailView
                // action can open/close a Modal exactly like a standalone
                // Button (Button honors these via _applyModalTriggers). Without
                // this a modal-only action here silently no-ops.
                if (a['opens_modal'] != null) 'opens_modal': a['opens_modal'],
                if (a['closes_modal'] != null)
                  'closes_modal': a['closes_modal'],
                'variant': a['variant'] ?? 'secondary',
                if (a['tone'] != null) 'tone': a['tone'],
                if (a['confirm'] != null) 'confirm': a['confirm'],
              }),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: kids,
    );
  }

  Widget _keyValue(BuildContext context) {
    final tok = t(context);
    final items = (node['items'] as List?)?.whereType<Map>().toList() ?? [];
    if (items.isEmpty) return const SizedBox.shrink();
    // UX-AUDIT H1: A ROW WITH NOTHING TO SAY IS NOT DRAWN. "When and where"
    // bound to an event with no date yet showed a "When" label beside a blank,
    // which reads as broken rather than as not-decided. Renderer-owned so it
    // holds for every page and every fact a row binds (cost, arrival note…).
    // The owner in edit mode still sees every row, so an empty one can be
    // filled in where it stands.
    final editing = EditScope.of(context) &&
        _hostViewer(state);
    // A ROW'S OWN GATE (walk, Journeys 11–14): "Where" was shown to the owner
    // twice – this row for guests and the owner's editor of the same words
    // under it. A row takes the node gates' vocabulary (`visible_when`,
    // `hidden_when`), permissive like theirs, and holds in edit mode too: the
    // owner fills it in with the editor.
    bool rowGate(Map it) {
      final show = it['visible_when'];
      if (show != null && !StateResolver.resolveGate(show, state, orElse: true)) return false;
      final hide = it['hidden_when'];
      if (hide != null && StateResolver.resolveGate(hide, state, orElse: false)) return false;
      return true;
    }
    final shown = <int>[
      for (var i = 0; i < items.length; i++)
        if (rowGate(items[i]) &&
            (editing || StateResolver.resolveString(items[i]['value'], state).trim().isNotEmpty))
          i,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final i in shown)
          Builder(
            builder: (context) {
              final item = items[i];
              return Container(
                padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: tok.hairline)),
                ),
                child: _safeRow(crossAxisAlignment: CrossAxisAlignment.start, [
                  Expanded(
                    flex: 2,
                    child: _maybeEditableText(
                      context,
                      display: StateResolver.resolveString(
                        item['label'],
                        state,
                      ),
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'medium',
                        color: tok.textMuted,
                      ),
                      expr: item['label'],
                      slot: 'items_${i}_label',
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: _maybeEditableText(
                      context,
                      display: StateResolver.resolveString(
                        item['value'],
                        state,
                      ),
                      align: TextAlign.right,
                      style: tok.bodyStyle(
                        'sm',
                        color: _hasOwnAccent ? tok.accentInk : tok.textStrong,
                      ),
                      expr: item['value'],
                      slot: 'items_${i}_value',
                    ),
                  ),
                ]),
              );
            },
          ),
      ],
    );
  }

  // MATCH — declarative value→node lookup (NOT logic). Resolves "value" and
  // renders the child node under the matching key in "cases", else "default",
  // else nothing. Collapses the ubiquitous "show A when status is X, B when Y"
  // pattern that otherwise needs two nodes each gated by visible_when/hidden_when
  // (or a denormalized boolean). Stays fully declarative — it's a lookup table.
  //   {"type":"Match","value":"$item.status","cases":{
  //     "open":{"type":"Badge","content":"Open","tone":"warning"},
  //     "covered":{"type":"Badge","content":"Covered","tone":"success"}},
  //    "default":{"type":"Badge","content":"—","tone":"muted"}}
  Widget _match(BuildContext context) {
    final value = StateResolver.resolveString(node['value'], state);
    final cases = node['cases'];
    final resolved = cases is Map && cases[value] != null ? value : value.trim();
    final live = cases is Map && cases[resolved] != null ? 'case/$resolved' : 'fallback';
    final id = '${node['nid'] ?? path}';
    final editing = EditScope.of(context);
    final labels = editing ? _inspectionLabels(node) : const <String, String>{};
    final selected = editing ? ephemeral.get<Map>(_inspectionKey, const {})[id] : null;
    final choice = labels.containsKey(selected) ? selected as String : live;
    final fallback = choice == 'fallback';
    final name = fallback ? '' : choice.substring(5);
    final prefix = <Object>[
      if (!fallback) ...['cases', name] else 'default',
    ];
    final branch = fallback ? node['default'] : (cases is Map ? cases[name] : null);

    Widget branchChild(Map kid, int index, bool inList) => _child(
      context,
      kid,
      index,
      slotKey: choice,
      readOnlyPreview: selected != null,
      slotJsonPath: jsonPath == null ? null : [...jsonPath!, ...prefix, if (inList) index],
      slotSiblings: inList ? (branch as List).length : 1,
    );
    final kids = <Widget>[
      if (branch is Map) branchChild(branch, 0, false),
      if (branch is List)
        for (var i = 0; i < branch.length; i++)
          if (branch[i] is Map) branchChild(branch[i] as Map, i, true),
    ];
    if (kids.isEmpty && editing && branch is List && jsonPath != null && onNodeOp != null) {
      kids.add(
        _AddBlockButton(
          onTap: () => onNodeOp!(
            'add_into',
            [...jsonPath!, ...prefix, branch.length],
            'Match',
            {'anchor': labels[choice]},
          ),
        ),
      );
    }
    if (kids.isEmpty && editing && labels.isNotEmpty) {
      kids.add(
        PopupMenuButton<String>(
          tooltip: 'View an outcome',
          onSelected: (choice) =>
              ephemeral.set(_inspectionKey, {...ephemeral.get<Map>(_inspectionKey, const {}), id: choice}),
          itemBuilder: (_) => [for (final e in labels.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
          child: Text('View an outcome', style: t(context).bodyStyle('sm', color: t(context).accentInk)),
        ),
      );
    }
    final body = kids.isEmpty
        ? const SizedBox.shrink()
        : kids.length == 1
        ? kids.first
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < kids.length; i++) ...[
                if (i > 0) SizedBox(height: t(context).space('snug')),
                kids[i],
              ],
            ],
          );
    return editing ? _EditInspection(id: id, labels: labels, child: body) : body;
  }

  Widget _emptyState(BuildContext context) {
    final tok = t(context);
    final bound = node['empty_when'];
    if (bound != null) {
      final resolved = StateResolver.resolve(bound, state);
      final isEmpty =
          resolved == null ||
          (resolved is List && resolved.isEmpty) ||
          (resolved is String && resolved.isEmpty);
      if (!isEmpty) return const SizedBox.shrink();
    }
    final icon = StateResolver.resolveString(node['icon'], state);
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    return _emptyStateView(
      context,
      icon,
      title,
      subtitle,
      titleExpr: node['title'],
      subtitleExpr: node['subtitle'],
    );
  }

  // Shared empty-state visual: used by the standalone EmptyState component AND
  // the inline `empty` prop on data components (List/Table/Chart), so a data
  // view can declare its own empty message in ONE prop instead of a sibling node.
  Widget _emptyStateView(
    BuildContext context,
    String icon,
    String title,
    String subtitle, {
    dynamic titleExpr,
    dynamic subtitleExpr,
  }) {
    final tok = t(context);
    return Container(
      width: double.infinity,
      padding: tok.padSymmetric(v: 'xloose', h: 'relaxed'),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // DESIGNED BADGE — a brand-tinted two-tone disc with a soft halo
          // behind the icon, instead of a bare floating emoji. Renderer-owned
          // polish: every empty state (inline "empty" specs and the EmptyState
          // component alike) inherits it with zero AST involvement, and it
          // follows the app's vibe via accent/accentSecondary.
          if (icon.isNotEmpty)
            Container(
              width: 84,
              height: 84,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.alphaBlend(
                      tok.accent.withOpacity(tok.isDark ? 0.26 : 0.13),
                      tok.surface,
                    ),
                    Color.alphaBlend(
                      tok.accentSecondary.withOpacity(tok.isDark ? 0.20 : 0.09),
                      tok.surface,
                    ),
                  ],
                ),
                border: Border.all(color: tok.accent.withOpacity(0.18)),
                boxShadow: [
                  BoxShadow(
                    color: tok.accent.withOpacity(tok.isDark ? 0.28 : 0.12),
                    blurRadius: 26,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: _looksLikeIconName(icon)
                  ? Icon(_iconData(icon), size: 40, color: tok.accentInk)
                  : Text(icon, style: const TextStyle(fontSize: 36)),
            ),
          if (title.isNotEmpty) ...[
            SizedBox(height: tok.space('snug')),
            _maybeEditableText(
              context,
              display: title,
              align: TextAlign.center,
              style: tok.headingStyle('h3'),
              expr: titleExpr,
              slot: 'title',
            ),
          ],
          if (subtitle.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            _maybeEditableText(
              context,
              display: subtitle,
              align: TextAlign.center,
              style: tok.bodyStyle('sm', color: tok.textMuted),
              expr: subtitleExpr,
              slot: 'subtitle',
            ),
          ],
        ],
      ),
    );
  }

  // Render a data component's inline `empty` spec ({icon,title,subtitle}) when
  // its source is empty; null when no spec is declared (caller renders nothing).
  Widget? _inlineEmpty(BuildContext context, dynamic spec) {
    // A BARE STRING IS A PLAIN LINE — the contract Rsvp already implements and
    // names ("empty" is a plain line here (the doctrine's shape); a map spec
    // still works through the shared inline empty state), and StickerWall after
    // it. Every OTHER component's reader goes through this helper, which
    // returned null for a String: the declared message rendered as NOTHING.
    // Five of them ship that way in the corpus today, including game-day's
    // StandingsTable, and the doctrine's own worked examples pass strings — so
    // a generated build that copies the examples gets a blank surface, which is
    // the exact failure the required-empty-state rule exists to prevent.
    if (spec is String) {
      final line = StateResolver.resolveString(spec, state);
      if (line.isEmpty) return null;
      final tok = t(context);
      return Padding(
        padding: EdgeInsets.symmetric(vertical: tok.space('normal')),
        child: Text(line, style: tok.bodyStyle('md', color: tok.textMuted)),
      );
    }
    if (spec is! Map) return null;
    return _emptyStateView(
      context,
      StateResolver.resolveString(spec['icon'], state),
      StateResolver.resolveString(spec['title'], state),
      StateResolver.resolveString(spec['subtitle'], state),
    );
  }

  // CART — batteries-included order summary over a line-item array (usually a
  // per-customer "$local.cart"). Renders each line, PARSES the price field to a
  // number and SUMS the total client-side — the thing derived keys can't do over
  // a $local array (and can't do at all on "$3.50" string prices) — plus optional
  // per-line remove, optional tax/fee/discount lines, and a checkout button. One
  // node replaces a hand-wired List + total + place-order Button.
  //   {"type":"Cart","data_source":"$local.cart","price_field":"price",
  //    "name_field":"name","qty_field":"qty","image_field":"emoji",
  //    "remove_action":"remove_from_cart","action_id":"place_order",
  //    "submit_label":"Place order","empty":{...},
  //    "extra_lines":[{"label":"Tax","amount":1.20}]}
  Widget _cart(BuildContext context) {
    final tok = t(context);
    final items = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (items.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final nameKey = (node['name_field'] ?? 'name').toString();
    final priceKey = (node['price_field'] ?? 'price').toString();
    final qtyKey = node['qty_field']?.toString();
    final imgKey = (node['image_field'] ?? node['emoji_field'] ?? 'emoji')
        .toString();
    final idKey = (node['id_field'] ?? 'id').toString();
    final removeAction = node['remove_action'] as String?;
    // Optional inline quantity steppers (−/+ per line), when the cart tracks a
    // qty_field and the template wires increment/decrement actions on it.
    final incAction = node['increment_action'] as String?;
    final decAction = node['decrement_action'] as String?;
    final qtyControls =
        qtyKey != null && (incAction != null || decAction != null);
    final submitAction = node['action_id'] as String?;
    final rawSubmit = StateResolver.resolveString(node['submit_label'], state);
    final submitLabel = rawSubmit.isEmpty ? 'Place order' : rawSubmit;
    final rawTotal = StateResolver.resolveString(node['total_label'], state);
    final totalLabel = rawTotal.isEmpty ? 'Total' : rawTotal;

    // Currency inferred from the first price string ("$3.50" -> "$"), so the
    // total matches the currency the prices are written in with no config. WHEN
    // NO PRICE CARRIES ONE the fallback is the EVENT's currency, not dollars:
    // prices on an event page are usually plain numbers, and a hardcoded "$" is
    // the wrong fact about money on every event outside the US — the CURRENCY
    // pass removed exactly this from three clients.
    String symbol = '';
    for (final it in items) {
      final m = RegExp(r'^\s*([^\d.\s-]+)').firstMatch('${it[priceKey] ?? ''}');
      if (m != null) {
        symbol = m.group(1)!.trim();
        break;
      }
    }
    double parsePrice(dynamic v) {
      if (v is num) return v.toDouble();
      return double.tryParse(
            '${v ?? ''}'.replaceAll(RegExp(r'[^0-9.\-]'), ''),
          ) ??
          0;
    }

    // THE BAG READS THE TABLE (MANUAL-LIFECYCLE-AUDIT F103, Journey 79). A
    // line is copied when it goes in the bag, and checkout prices it from the
    // page's own row – so after the baker corrected a price, the bag said
    // one total and the order another. With `prices_from` (the item list)
    // a line shows its item's current name and price, matched by the line's
    // `item_field` (default "item_id") to the item's id.
    final live = <String, Map>{};
    if (node['prices_from'] != null) {
      for (final r in StateResolver.resolveList(node['prices_from'], state)) {
        if (r is Map && r['id'] != null) live['${r['id']}'] = r;
      }
    }
    final itemKey = (node['item_field'] ?? 'item_id').toString();

    double total = 0;
    final lines = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final line = items[i];
      final row = live['${line[itemKey] ?? ''}'];
      final it = row == null
          ? line
          : {
              ...line,
              if (row[nameKey] != null) nameKey: row[nameKey],
              if (row[priceKey] != null) priceKey: row[priceKey],
            };
      final name = '${it[nameKey] ?? ''}';
      final img = '${it[imgKey] ?? ''}';
      final unit = parsePrice(it[priceKey]);
      final qty = qtyKey != null
          ? (num.tryParse('${it[qtyKey]}')?.toDouble() ?? 1.0)
          : 1.0;
      total += unit * qty;
      final qtyLabel = (qtyKey != null && qty != 1)
          ? '${qty.toStringAsFixed(0)} × '
          : '';
      lines.add(
        Padding(
          padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
          child: Row(
            children: [
              if (img.isNotEmpty) ...[
                _glyph(img, size: 20, color: tok.textStrong),
                SizedBox(width: tok.space('snug')),
              ],
              Expanded(
                child: Text(
                  qtyControls ? name : '$qtyLabel$name',
                  style: tok.bodyStyle('md', color: tok.textStrong),
                ),
              ),
              if (qtyControls) ...[
                if (decAction != null && qty > 1)
                  _Pressable(
                    ephemeral: ephemeral,
                    pathKey: '$path#cartdec#$i',
                    onTap: () => onAction?.call(decAction, it[idKey] ?? it),
                    builder: (_, __) => Icon(
                      Icons.remove_circle_outline,
                      size: 20,
                      color: tok.textMuted,
                    ),
                  )
                else if (decAction != null)
                  SizedBox(width: 20 + tok.space('tight')),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: tok.space('tight')),
                  child: Text(
                    qty.toStringAsFixed(0),
                    style: tok.bodyStyle(
                      'md',
                      weight: 'semibold',
                      color: tok.textStrong,
                    ),
                  ),
                ),
                if (incAction != null)
                  _Pressable(
                    ephemeral: ephemeral,
                    pathKey: '$path#cartinc#$i',
                    onTap: () => onAction?.call(incAction, it[idKey] ?? it),
                    builder: (_, __) => Icon(
                      Icons.add_circle_outline,
                      size: 20,
                      color: tok.accentInk,
                    ),
                  ),
                SizedBox(width: tok.space('snug')),
              ],
              Text(
                Formatters.money(unit * qty, symbol),
                style: tok.bodyStyle(
                  'md',
                  weight: 'semibold',
                  color: tok.textStrong,
                ),
              ),
              if (removeAction != null) ...[
                SizedBox(width: tok.space('tight')),
                _Pressable(
                  ephemeral: ephemeral,
                  pathKey: '$path#cartrm#$i',
                  onTap: () => onAction?.call(removeAction, it[idKey] ?? it),
                  builder: (_, __) =>
                      Icon(Icons.close, size: 18, color: tok.textMuted),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // Optional flat tax/fee/discount lines (amount may be negative).
    final extras = node['extra_lines'];
    if (extras is List) {
      for (final e in extras.whereType<Map>()) {
        final amt = _optDouble(e['amount']) ?? 0;
        total += amt;
        lines.add(
          Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    StateResolver.resolveString(e['label'], state),
                    style: tok.bodyStyle('sm', color: tok.textMuted),
                  ),
                ),
                Text(
                  Formatters.money(amt, symbol),
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ],
            ),
          ),
        );
      }
    }

    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        border: Border.all(color: tok.border),
        borderRadius: tok.brFor('card'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ...lines,
          Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
            child: Divider(height: 1, color: tok.border),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  totalLabel,
                  style: tok.bodyStyle(
                    'lg',
                    weight: 'bold',
                    color: tok.textStrong,
                  ),
                ),
              ),
              Text(
                Formatters.money(total, symbol),
                style: tok.bodyStyle('lg', weight: 'bold', color: tok.accentInk),
              ),
            ],
          ),
          if (submitAction != null) ...[
            SizedBox(height: tok.space('normal')),
            Builder(
              builder: (_) {
                // Optional gating, same as Button: "requires" (all must be truthy)
                // and/or "disabled_when_empty" (one path). Lets checkout wait on
                // name/time without any extra action logic.
                final reqs = <String>[
                  if (node['disabled_when_empty'] is String)
                    node['disabled_when_empty'] as String,
                  ...((node['requires'] as List?)?.whereType<String>() ??
                      const []),
                ];
                final canSubmit = reqs.every(
                  (p) => StateResolver.resolveBool(p, state),
                );
                // CHECKOUT CONTRACT: hand the action the cart CONTENTS, not just
                // the author payload. `lines` (the resolved cart rows) + `total`
                // (client-computed) + `count` let a plain record action persist
                // the order, and let the `checkout` primitive fall back to the
                // payload when its `cart` path can't resolve server-side. The
                // total here is convenience/display — `checkout` recomputes the
                // authoritative total from stock prices server-side, so a tampered
                // client total can never understate what's owed.
                final base = _resolvePayload(node['action_payload']);
                final payload = <String, dynamic>{
                  if (base is Map)
                    ...base.map((k, v) => MapEntry(k.toString(), v)),
                  'lines': items,
                  'total': double.parse(total.toStringAsFixed(2)),
                  'count': items.length,
                };
                return SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: tok.accent),
                    onPressed:
                        canSubmit ? () => onAction?.call(submitAction, payload) : null,
                    child: Text(submitLabel),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  // SETTLEMENT — batteries-included "who owes whom" for a bill/expense split.
  // Given members + expenses (even split across all members), it computes each
  // person's NET (paid − fair share) and the MINIMAL set of transfers to square
  // up — both impossible with derived keys (you can't subtract the scalar fair
  // share from a per-payer aggregate, and there's no debt-simplification op).
  //   {"type":"Settlement","members_source":"$state.members","member_name_field":"name",
  //    "expenses_source":"$state.expenses","amount_field":"amount","payer_field":"paid_by",
  //    "currency":"$","empty":{...}}
  // SETTLEMENT — net balances and the fewest payments that square everyone up.
  //
  // IDENTITY: every member gets a canonical KEY (their id when the record has
  // one, their display name when it doesn't), and every reference in the ledger
  // — payer_field, split_among, shares, and a settlement's from/to — is matched
  // against BOTH that id and that name.
  //
  // It used to key on names alone: `paid` and `owed` were maps from
  // member_name_field, and payer_field was compared straight against them. That
  // silently freezes identity at write time. Rename a member — an ordinary,
  // encouraged edit — and every expense they ever paid stops matching anyone:
  // their payments vanish from `paid`, everyone's net shifts, and the settle-up
  // list confidently instructs the wrong people to pay each other. No error, no
  // blank, just wrong money.
  //
  // The dual match is what makes fixing it safe. Every shipped expense app has a
  // name-keyed ledger, so id-only lookup would zero out their history on deploy;
  // and a ledger that starts writing ids after an edit still has to read its own
  // past. Both spellings resolving to the same member is what lets an app
  // migrate row by row instead of all at once.
  //
  // Names remain first-class on purpose. A split between "me, my brother, the
  // landlord" has no member records to take ids from, and requiring them would
  // make the simplest case unbuildable.
  Widget _settlement(BuildContext context) {
    final tok = t(context);
    final nameKey = (node['member_name_field'] ?? 'name').toString();
    final idKey = (node['member_id_field'] ?? 'id').toString();

    final memberNames = <String>[]; // canonical keys, in roster order
    final labelOf = <String, String>{}; // key -> display name
    final aliasKey = <String, String>{}; // id AND name -> key
    // P2P-PLAN §1. Pay is offered only when the roster IS the platform's own
    // ($rsvp.going and friends), because only then is the id field a member id
    // the server can resolve a payment handle for. A page-authored roster
    // (expense-splitter types its members in and mints uuids) has ids that name
    // nobody, and offering a Pay that fails with "no payment method set up"
    // is a worse answer than offering none.
    final rosterIsPlatform =
        '${node['members_source'] ?? ''}'.trimLeft().startsWith(r'$rsvp.');
    final payableKeys = <String>{}; // keys that are resolvable member ids

    for (final m in StateResolver.resolveList(node['members_source'], state)) {
      final name = (m is Map ? '${m[nameKey] ?? ''}' : '$m').trim();
      final id = (m is Map ? '${m[idKey] ?? ''}' : '').trim();
      final key = id.isNotEmpty ? id : name;
      if (key.isEmpty || memberNames.contains(key)) continue;
      if (id.isNotEmpty && rosterIsPlatform) payableKeys.add(key);
      memberNames.add(key);
      labelOf[key] = name.isNotEmpty ? name : id;
      aliasKey[key] = key;
      if (name.isNotEmpty) aliasKey[name] = key;
      if (id.isNotEmpty) aliasKey[id] = key;
    }

    // P2P-PLAN §1. Who is looking, resolved to a canonical roster key, so a
    // transfer row can offer "Pay" on the debt that is actually theirs — and
    // null for a viewer who is not on the roster, which correctly offers
    // nothing. `payableKeys` is the narrower half: a canonical key is only a
    // MEMBER the server can resolve a payment handle for when it came from the
    // roster's id field. Where the roster is names only, the key is a name,
    // capability_allowed? would find nobody, and the honest answer is to show
    // no button rather than one that fails with the wrong reason.
    final viewerKey = aliasKey[StateResolver.resolveString(r'$context.caller_id', state)];

    // Resolve any ledger reference — an id, a name, whatever an older row
    // happens to hold — to the canonical key. Unknown references (a member who
    // was removed) resolve to null and are skipped, exactly as an unmatched
    // name was before.
    String? memberKey(dynamic raw) {
      final s = '${raw ?? ''}'.trim();
      return s.isEmpty ? null : aliasKey[s];
    }

    // WALK-LOG Journey 31: WHOEVER PAID IS IN THE SPLIT. On the guest list
    // the roster is the people who said Going, and a host who never taps
    // Going is not on it – so the $840 cabin they paid for was credited to
    // nobody, every guest "owed" a share of it to no one, and the box read
    // "All settled up" under the debts. A payer the roster doesn't hold
    // joins it, named as the cost was logged (`<payer_field>_name`). Not
    // while the list is locked for this viewer: there the split says why.
    final payerField = (node['payer_field'] ?? 'paid_by').toString();
    final rosterLocked = (() {
      final rsvpFact = state[r'$rsvp'];
      return '${node['members_source'] ?? ''}'.startsWith(r'$rsvp.') && rsvpFact is Map && rsvpFact['lists_locked'] == true;
    })();
    if (!rosterLocked) {
      for (final e in StateResolver.resolveList(node['expenses_source'], state).whereType<Map>()) {
        final raw = '${e[payerField] ?? ''}'.trim();
        if (raw.isEmpty || aliasKey.containsKey(raw)) continue;
        final label = '${e['${payerField}_name'] ?? ''}'.trim();
        memberNames.add(raw);
        labelOf[raw] = label.isNotEmpty ? label : raw;
        aliasKey[raw] = raw;
        if (label.isNotEmpty) aliasKey.putIfAbsent(label, () => raw);
        if (rosterIsPlatform && int.tryParse(raw) != null) payableKeys.add(raw);
      }
    }

    if (memberNames.isEmpty) {
      // THE ROSTER IS THE PLATFORM'S, AND IT IS GATED. When members_source
      // reads the RSVP roster and this viewer is not admitted to the guest
      // list, the list arrives empty — say why, rather than showing an empty
      // state that reads as "nobody has spent anything yet". Same rule as the
      // locked address: the payload carries the reason, so the page never
      // just goes quiet.
      final src = '${node['members_source'] ?? ''}';
      final rsvpFact = state[r'$rsvp'];
      final locked = rsvpFact is Map && rsvpFact['lists_locked'] == true;
      if (src.startsWith(r'$rsvp.') && locked) {
        return Padding(
          padding: tok.pad('snug'),
          child: Text(
            'The split is shown to people on the guest list.',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        );
      }
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final amountKey = (node['amount_field'] ?? 'amount').toString();
    final payerKey = (node['payer_field'] ?? 'paid_by').toString();
    // THE EVENT'S MONEY unless this node names another (an ISO code or a bare
    // symbol) — Formatters.money resolves all three cases. This used to prepend
    // the prop verbatim and default to "$", so binding $context.event.currency,
    // which is the ISO code the platform actually publishes, printed "GBP12.50",
    // and binding nothing printed dollars on a London event.
    final declaredCurrency = StateResolver.resolveString(node['currency'], state);
    String money(num v) => Formatters.money(v, declaredCurrency);

    double parse(dynamic v) => v is num
        ? v.toDouble()
        : (double.tryParse('${v ?? ''}'.replaceAll(RegExp(r'[^0-9.\-]'), '')) ??
              0);

    // Per-expense split: an expense may carry "shares" (a {name: weight} map) OR
    // "split_among" (a subset of member names, split evenly). Absent → even split
    // across ALL members. Each member's OWED is summed across expenses from their
    // portion; net = paid − owed. This is real bill-splitting ("just the 3 of us",
    // "Sam covers 2 shares"), not a flat everyone-splits-everything.
    final splitKey = (node['split_field'] ?? 'split_among').toString();
    final sharesKey = (node['shares_field'] ?? 'shares').toString();
    double totalSpent = 0;
    final paid = {for (final n in memberNames) n: 0.0};
    final owed = {for (final n in memberNames) n: 0.0};
    for (final e in StateResolver.resolveList(
      node['expenses_source'],
      state,
    ).whereType<Map>()) {
      final amt = parse(e[amountKey]);
      totalSpent += amt;
      final p = memberKey(e[payerKey]);
      if (p != null) paid[p] = paid[p]! + amt;

      final weights = <String, double>{};
      final shares = e[sharesKey];
      final splitAmong = e[splitKey];
      if (shares is Map && shares.isNotEmpty) {
        shares.forEach((k, v) {
          final n = memberKey(k);
          final w = parse(v);
          if (n != null && w > 0) weights[n] = w;
        });
      } else if (splitAmong is List && splitAmong.isNotEmpty) {
        for (final s in splitAmong) {
          final n = memberKey(s);
          if (n != null) weights[n] = 1.0;
        }
      }
      if (weights.isEmpty) {
        for (final n in memberNames) {
          weights[n] = 1.0;
        }
      }
      final totalW = weights.values.fold(0.0, (a, b) => a + b);
      if (totalW > 0) {
        weights.forEach((n, w) => owed[n] = owed[n]! + amt * (w / totalW));
      }
    }
    final net = {for (final n in memberNames) n: paid[n]! - owed[n]!};

    // Apply already-recorded payments so squared-up debts clear. Each settlement
    // {from,to,amount} is a direct transfer: `from` paid down what they owed
    // (net += amount), `to` collected what they were owed (net -= amount).
    final settleAction = node['settle_action'] as String?;
    for (final s in StateResolver.resolveList(
      node['settlements_source'],
      state,
    ).whereType<Map>()) {
      final from = memberKey(s['from']);
      final to = memberKey(s['to']);
      final amt = parse(s['amount']);
      if (from != null) net[from] = net[from]! + amt;
      if (to != null) net[to] = net[to]! - amt;
    }

    // Per-person balance rows.
    final rows = <Widget>[];
    for (final n in memberNames) {
      final v = net[n]!;
      final owed = v >= 0;
      final color = v.abs() < 0.005
          ? tok.textMuted
          : tok.toneColor(owed ? 'success' : 'danger');
      rows.add(
        Padding(
          padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  labelOf[n] ?? n,
                  style: tok.bodyStyle('md', color: tok.textStrong),
                ),
              ),
              // Room for the amount at large text: it wraps rather than running
              // past the card (a payer's "+$840.00" beside their name).
              Flexible(
                child: Text(
                  v.abs() < 0.005
                      ? 'settled'
                      : '${owed ? '+' : '-'}${money(v.abs())}',
                  textAlign: TextAlign.end,
                  style: tok.bodyStyle('md', weight: 'semibold', color: color),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Minimal transfers: greedy match largest debtor to largest creditor.
    final creditors = <List<dynamic>>[]; // [name, amount>0]
    final debtors = <List<dynamic>>[]; //  [name, owed>0]
    net.forEach((k, v) {
      if (v > 0.005) creditors.add([k, v]);
      if (v < -0.005) debtors.add([k, -v]);
    });
    creditors.sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    debtors.sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    final transfers = <Widget>[];
    var ci = 0, di = 0;
    while (ci < creditors.length && di < debtors.length) {
      final amt = ((debtors[di][1] as double) < (creditors[ci][1] as double))
          ? debtors[di][1] as double
          : creditors[ci][1] as double;
      final from = '${debtors[di][0]}';
      final to = '${creditors[ci][0]}';
      final fromLabel = labelOf[from] ?? from;
      final toLabel = labelOf[to] ?? to;
      final transferAmt = amt;
      transfers.add(
        Padding(
          padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '$fromLabel  →  $toLabel',
                  style: tok.bodyStyle('sm', color: tok.textStrong),
                ),
              ),
              // The amount and its buttons wrap under each other when the row
              // is narrow (a device at large text): with whoever paid in the
              // split, the cabin's kitty drew its Pay and Mark paid rows, and
              // side by side they ran past the card.
              Flexible(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: tok.space('xtight'),
                  children: [
                    Text(
                      money(transferAmt),
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'semibold',
                        color: tok.accentInk,
                      ),
                    ),
                    // P2P-PLAN §1: PAY, on your own debt only. Settlement worked out
                    // who owes whom and then stopped — the debtor left the event to
                    // pay and came back to tick a box. Every half of the handoff
                    // already existed on both sides; this is the affordance that
                    // reaches them. Not shown to anyone but the debtor, and not shown
                    // at all when the payee is not a resolvable member.
                    if (onAction != null &&
                        viewerKey != null &&
                        from == viewerKey &&
                        payableKeys.contains(to)) ...[
                      SizedBox(width: tok.space('snug')),
                      _Pressable(
                        ephemeral: ephemeral,
                        pathKey: '$path#pay#$di#$ci',
                        onTap: () => onAction?.call(kPayMemberAction, {
                          'member': to,
                          'amount': double.parse(transferAmt.toStringAsFixed(2)),
                        }),
                        builder: (_, __) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: tok.space('snug'),
                            vertical: tok.space('xtight'),
                          ),
                          decoration: BoxDecoration(
                            color: tok.accent,
                            borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                          ),
                          child: Text(
                            'Pay',
                            style: tok.bodyStyle(
                              'xs',
                              weight: 'semibold',
                              color: tok.onAccent,
                            ),
                          ),
                        ),
                      ),
                    ],
                    // "Mark paid" — records the payment so this debt clears next render.
                    // CRUD-PLAN §7.4: only the two people in THIS transfer, or a
                    // host. It was on every row for every viewer, so anyone could
                    // clear anyone's debt. A VIEW gate: the settlement row names
                    // people by the roster's keys, which are names on a roster
                    // without ids, so the server has no identity to hold it to.
                    if (settleAction != null &&
                        ((viewerKey != null && (from == viewerKey || to == viewerKey)) ||
                            StateResolver.resolveBool(r'$context.is_host', state) ||
                            StateResolver.resolveBool(r'$context.is_owner', state))) ...[
                      SizedBox(width: tok.space('snug')),
                      _Pressable(
                        ephemeral: ephemeral,
                        pathKey: '$path#settle#$di#$ci',
                        // from/to are the CANONICAL keys (ids when the roster has
                        // them), so a settlement recorded today keeps matching after a
                        // rename. from_name/to_name ride along for display copy — a
                        // toast or a history row that wants "Sam paid Alex" shouldn't
                        // have to join back through the roster to get there.
                        onTap: () => onAction?.call(settleAction, {
                          'from': from,
                          'to': to,
                          'from_name': fromLabel,
                          'to_name': toLabel,
                          'amount': double.parse(transferAmt.toStringAsFixed(2)),
                        }),
                        builder: (_, __) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: tok.space('snug'),
                            vertical: tok.space('xtight'),
                          ),
                          decoration: BoxDecoration(
                            color: tok.surfaceInset,
                            borderRadius: BorderRadius.circular(
                              tok.radiusFor('pill'),
                            ),
                          ),
                          child: Text(
                            'Mark paid',
                            style: tok.bodyStyle(
                              'xs',
                              weight: 'semibold',
                              color: tok.accentInk,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      debtors[di][1] = (debtors[di][1] as double) - amt;
      creditors[ci][1] = (creditors[ci][1] as double) - amt;
      if ((debtors[di][1] as double) < 0.005) di++;
      if ((creditors[ci][1] as double) < 0.005) ci++;
    }

    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        border: Border.all(color: tok.border),
        borderRadius: tok.brFor('card'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ...rows,
          if (transfers.isNotEmpty) ...[
            Padding(
              padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
              child: Divider(height: 1, color: tok.border),
            ),
            Text(
              'Settle up',
              style: tok.bodyStyle('sm', weight: 'bold', color: tok.textMuted),
            ),
            SizedBox(height: tok.space('xtight')),
            ...transfers,
          // "Settled" only when it is: every balance at zero. With no
          // payment to draw and a balance left, saying it was a false comfort
          // (WALK-LOG Journey 31).
          ] else if (totalSpent > 0 && net.values.every((v) => v.abs() < 0.005)) ...[
            SizedBox(height: tok.space('tight')),
            Text(
              'All settled up 🎉',
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  // ==========================================================================
  // NAVIGATION  (Tabs are observable $local state; current_tab drives panels)
  // ==========================================================================

  // A horizontally-scrollable tab bar. On a narrow phone a fixed Row of tabs
  // overflows and clips the tabs past the screen edge — you literally can't
  // reach them. Scrolling keeps every tab swipeable while the bottom rule still
  // spans the full width. Tab items keep their natural width.
  Widget _scrollableTabBar(
    BuildContext context,
    Color borderColor,
    List<Widget> tabItems,
  ) {
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: borderColor)),
      ),
      child: _EdgeFadeHScroll(
        child: Row(mainAxisSize: MainAxisSize.min, children: tabItems),
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final tok = t(context);
    final tabs =
        (node['tabs'] as List?)?.map((e) => e.toString()).toList() ?? [];
    // Accept `bind` as a fallback for `active_tab`: models sometimes wire the
    // selected-tab key as `bind` (like an input) instead of `active_tab`. Purely
    // additive — when active_tab is present it wins, so correct tabs are unchanged.
    // When the author declared no binding at all, read the conventional
    // $local.active_tab key that _tabPanel already falls back to — so a bare
    // Tabs node and its panels agree on one source without either declaring it.
    final active = StateResolver.resolveString(
      node['active_tab'] ?? node['bind'] ?? r'$local.active_tab',
      state,
    );
    final actionId = node['action_id'] as String?;

    final bar = _scrollableTabBar(context, tok.border, [
      for (final tab in tabs)
        _Pressable(
          ephemeral: ephemeral,
          pathKey: '$path#tab/$tab',
          // A Tabs bar with no action_id used to be INERT — onTap was null, so
          // every tap was a no-op and only whichever panel matched first was
          // ever reachable. Fall back to writing the conventional
          // $local.active_tab key. $local, never $state: a tab selection is
          // per-viewer, and syncing it would drag one person's navigation onto
          // everyone else's screen. An author-declared action_id still wins.
          // (TabView remains the right node for a self-contained tab set; this
          // only stops the Tabs + TabPanel pair from shipping dead.)
          onTap: () {
            if (actionId != null) {
              onAction?.call(actionId, tab);
            } else {
              onAction?.call('__input_update__', {
                'bind': r'$local.active_tab',
                'value': tab,
              });
            }
          },
          builder: (pressed, hovered) {
            final selected = tab == active;
            return Container(
              padding: tok.padSymmetric(h: 'snug', v: 'snug'),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: selected ? tok.accentInk : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Text(
                tab,
                style: tok.bodyStyle(
                  'md',
                  weight: selected ? 'semibold' : 'normal',
                  color: selected ? tok.textStrong : tok.textMuted,
                ),
              ),
            );
          },
        ),
    ]);

    // Models commonly nest the TabPanels INSIDE the Tabs node's `children`
    // (rather than as siblings after it). The bar alone would then render with
    // no panels at all — a blank tab area. Render any children below the bar;
    // each TabPanel self-gates on match_tab == current_tab, so only the active
    // one shows content. Sibling-placed panels keep working via normal flow.
    final panels = _children(context);
    if (panels.isEmpty) return bar;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [bar, ...panels],
    );
  }

  Widget _tabPanel(BuildContext context) {
    final match = StateResolver.resolveString(node['match_tab'], state);
    var current = StateResolver.resolveString(node['current_tab'], state);
    // Robustness: a TabPanel must compare against the SAME value a sibling Tabs
    // writes (its active_tab). Models frequently forget `current_tab` on the
    // panels, or bind it to the wrong scope ($state instead of $local) — which
    // resolves to empty and silently hides EVERY panel. When current_tab is
    // missing/empty, fall back to the conventional $local.active_tab key so a
    // Tabs bar wired to active_tab still drives its panels.
    if (current.isEmpty) {
      current = StateResolver.resolveString(r'$local.active_tab', state);
    }
    if (match != current) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: _children(context),
    );
  }

  // TabView: a self-contained tabbed container. It declares its tabs AND their
  // content in one node; the renderer owns the selected tab as EPHEMERAL
  // per-client state — so there's NO active_tab key, NO set_tab action, and NO
  // match_tab to keep in sync (the desync that blanks panels can't happen).
  // Each tab entry is {label, children:[...]} (title/content also accepted); a
  // bare string entry is a label with no content. Tolerant of malformed entries.
  // Use Tabs + TabPanel only when an ACTION must read or set the active tab.
  Widget _tabView(BuildContext context) {
    final tok = t(context);
    final raw = (node['tabs'] as List?) ?? const [];

    final tabs = <Map<String, dynamic>>[];
    for (final (index, entry) in raw.indexed) {
      if (entry is Map) {
        final label = StateResolver.resolveString(
          entry['label'] ?? entry['title'],
          state,
        );
        final field = entry['children'] != null ? 'children' : entry['content'] != null ? 'content' : 'children';
        final kids = entry[field];
        tabs.add({
          'field': field,
          'index': index,
          'label': label.isEmpty ? 'Tab ${tabs.length + 1}' : label,
          'children': kids is List ? kids : const [],
        });
      } else if (entry != null) {
        tabs.add({
          'label': '$entry',
          if (entry is String) 'field': 'children',
          'index': index,
          'children': const [],
        });
      }
    }
    if (tabs.isEmpty) return const SizedBox.shrink();

    var active = ephemeral.get<int>('$path#tabview', 0);
    if (active < 0 || active >= tabs.length) active = 0;

    // A desk row asked for a block inside one of these tabs (F32): open that
    // tab, once per request, and keep it as the tab in force.
    final reg = AnchorScope.maybeOf(context);
    final want = reg?.revealNid;
    if (reg != null && want != null && !reg.revealedTabs.contains(path)) {
      final i = tabs.indexWhere((tab) => _holdsNid(tab['children'], want));
      if (i >= 0) {
        reg.revealedTabs.add(path);
        active = i;
        WidgetsBinding.instance.addPostFrameCallback((_) => ephemeral.set('$path#tabview', i));
      }
    }

    final bar = _scrollableTabBar(context, tok.border, [
      for (var i = 0; i < tabs.length; i++)
        _Pressable(
          ephemeral: ephemeral,
          pathKey: '$path#tabview/$i',
          onTap: () => ephemeral.set('$path#tabview', i),
          builder: (pressed, hovered) {
            final selected = i == active;
            return Container(
              padding: tok.padSymmetric(h: 'snug', v: 'snug'),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: selected ? tok.accentInk : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Text(
                tabs[i]['label'] as String,
                style: tok.bodyStyle(
                  'md',
                  weight: selected ? 'semibold' : 'normal',
                  color: selected ? tok.textStrong : tok.textMuted,
                ),
              ),
            );
          },
        ),
    ]);

    final activeKids = tabs[active]['children'] as List;
    final field = tabs[active]['field'];
    final tabPath = jsonPath != null && field is String ? [...jsonPath!, 'tabs', tabs[active]['index'] as int, field] : null;
    // Space the tab's children like every other stacking container does
    // (Page/Band/Section via _gappedChildren) — otherwise the cards in a tab
    // butt against each other and read as one long unbroken form. A Spacer
    // child manages its own gap, so don't double it.
    final tabGap = tok.space('normal');
    final content = <Widget>[];
    for (var j = 0; j < activeKids.length; j++) {
      if (activeKids[j] is! Map) continue;
      final prevSpacer = j > 0 && activeKids[j - 1] is Map && activeKids[j - 1]['type'] == 'Spacer';
      final thisSpacer = activeKids[j]['type'] == 'Spacer';
      if (j > 0 && !prevSpacer && !thisSpacer) {
        content.add(SizedBox(height: tabGap));
      }
      content.add(_child(context, activeKids[j] as Map, j, slotKey: 'tab/$active',
        slotJsonPath: tabPath == null ? null : [...tabPath, j], slotSiblings: activeKids.length));
    }
    if (tabPath != null && EditScope.of(context) && onNodeOp != null && content.isEmpty) {
      content.add(_AddBlockButton(onTap: () => onNodeOp!('add_into', [...tabPath, 0], 'TabView', {'anchor': tabs[active]['label']})));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        bar,
        SizedBox(height: tok.space('normal')),
        _contentColumn(context, content),
      ],
    );
  }

  Widget _modal(BuildContext context) {
    final tok = t(context);

    // OPEN STATE. Two ways in, in priority order:
    //   1. An explicit "is_open" binding — the data-driven escape hatch (e.g.
    //      open whenever the cart is non-empty). Wins if present.
    //   2. Otherwise the renderer OWNS the open state in the ephemeral tier,
    //      keyed by the modal's "id". A trigger just declares
    //      "opens_modal":"<id>" and the built-in ×/scrim close it — no $local
    //      bool, no open/close actions to declare and keep in sync.
    final id = (node['id'] as String?)?.trim();
    final openKey = (id != null && id.isNotEmpty) ? 'modal_open#$id' : null;
    final bool isOpen;
    if (node.containsKey('is_open')) {
      isOpen = StateResolver.resolveBool(node['is_open'], state);
    } else {
      isOpen = openKey != null && ephemeral.get<bool>(openKey, false);
    }

    final closeAction = node['close_action'] as String?;
    // Every modal is dismissable by default — a modal with no way out is a UX
    // trap. "dismissable": false opts into a deliberate forced-choice modal.
    final dismissable = node['dismissable'] != false;

    void close() {
      if (openKey != null) ephemeral.set(openKey, false);
      if (closeAction != null) onAction?.call(closeAction, null);
    }

    // Built-in chrome: an optional "title" and (when dismissable) a close × in
    // the corner, so the app author never has to hand-build a header row or
    // remember to add a dismiss path.
    final title = StateResolver.resolveString(node['title'], state);
    final showHeader = title.isNotEmpty || dismissable;
    final header = !showHeader
        ? null
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: title.isEmpty
                    ? const SizedBox.shrink()
                    : Text(title, style: tok.headingStyle('h3')),
              ),
              if (dismissable)
                InkWell(
                  onTap: close,
                  borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 20, color: tok.textMuted),
                  ),
                ),
            ],
          );

    // The card is rebuilt with the CURRENT state every frame (form inputs and
    // their disabled/enabled states stay reactive). _ModalOverlay hoists it into
    // the root Overlay so it floats OVER the whole viewport behind a scrim —
    // instead of rendering inline below the page where it's easy to miss.
    final card = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: Variants.modalMaxWidth(node['size'] as String?),
      ),
      child: Container(
        margin: tok.pad('normal'),
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('surface'),
          boxShadow: tok.elevation(3),
        ),
        child: SingleChildScrollView(
          // A modal is a FOCUSED surface, but `isWide` keys off the window, so
          // a Page/Band nested in one used to believe it had the full ~1120px
          // platform column. Publish the card's REAL width so nested Bands
          // center on the card instead of overflowing it.
          child: LayoutBuilder(
            builder: (lctx, constraints) => HostPageWidthScope(
              width: constraints.maxWidth.isFinite ? constraints.maxWidth : null,
              child: _ModalScope(
                openKey: openKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (header != null) ...[
                      header,
                      SizedBox(height: tok.space('snug')),
                    ],
                    ..._children(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return _ModalOverlay(
      open: isOpen,
      tokens: tok,
      onScrimTap: dismissable ? close : null,
      child: card,
    );
  }

  // ==========================================================================
  // SHARED HELPERS
  // ==========================================================================

  dynamic _resolvePayload(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map) {
      return raw.map(
        (k, v) => MapEntry(k.toString(), StateResolver.resolve(v, state)),
      );
    }
    return StateResolver.resolve(raw, state);
  }
}
