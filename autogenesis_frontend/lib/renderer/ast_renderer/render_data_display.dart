part of '../ast_renderer.dart';

// Calendar, extended data display, data controls, voice recorder, audio player.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _DataDisplayBuilders on _RenderNode {

  /// Calendar: renders records that carry a date field, either as an agenda
  /// (events grouped under day headers, default) or a month grid. Reads:
  ///   data_source  — list of records
  ///   date_field   — key holding the date (default "date")
  ///   title        — event label key (default "title")
  ///   subtitle     — optional secondary line key
  ///   action_id    — tapping an event fires this with the full record
  ///   variant      — "month" for the grid; otherwise agenda
  // Calendar title/subtitle text resolution. Accept BOTH conventions so a
  // Calendar cell never silently renders blank:
  //   • a binding expression ("$item.name", "$item.rent_amount | currency") is
  //     resolved with the row injected as $item — so $item paths AND formatter
  //     pipes work exactly like they do in a List/Table row template;
  //   • a bare field key ("name") is read straight off the record.
  // These props were historically plain field keys, but generated builds
  // routinely emit $item bindings (the same syntax every other data component
  // uses), which used to resolve to nothing and leave the cell empty.
  String _calText(Map rec, String? spec) {
    if (spec == null) return '';
    final s = spec.toString();
    if (s.isEmpty) return '';
    final rowState = <String, dynamic>{...state, r'$item': rec};
    if (s.contains(r'$')) {
      return StateResolver.resolveString(s, rowState);
    }
    // A BARE FIELD NAME MAY STILL CARRY A FORMATTER. "rent_amount | currency"
    // is the natural thing to write when the slot is documented as a field
    // name, and the pipe is documented as universal — but the pipe parser is
    // anchored to a $-path, so the whole string used to be used as ONE map key
    // and resolved to empty while the value sat unread in the row. Rewrite it
    // to the $item form and let the one formatter implementation handle it.
    final pipe = s.indexOf('|');
    if (pipe > 0) {
      final field = s.substring(0, pipe).trim();
      if (field.isNotEmpty && !field.contains(' ')) {
        return StateResolver.resolveString(
          '\$item.$field ${s.substring(pipe)}',
          rowState,
        );
      }
    }
    return (_RenderNode._deepGet(rec, s) ?? '').toString();
  }

  Widget _calendar(BuildContext context) {
    final data = _shapeRows(
        StateResolver.resolveList(node['data_source'], state),
    ).whereType<Map>().toList();
    final dateField = node['date_field'] as String? ?? 'date';
    final titleKey = node['title'] as String? ?? 'title';
    final subtitleKey = node['subtitle'] as String?;
    final actionId = node['action_id'] as String?;

    // Bucket events by LOCAL day, keeping the parsed time for sorting/labels.
    // Records whose date can't be parsed go to `undated` and are surfaced (not
    // silently dropped), so a wrong date_field or an odd format stays visible
    // instead of producing a deceptively empty calendar.
    final byDay = <DateTime, List<_CalEvent>>{};
    final undated = <Map>[];
    for (final r in data) {
      final parsed = _RenderNode._parseEventDateTime(_RenderNode._deepGet(r, dateField));
      if (parsed == null) {
        undated.add(r);
        continue;
      }
      final dayKey = DateTime(
        parsed.when.year,
        parsed.when.month,
        parsed.when.day,
      );
      (byDay[dayKey] ??= []).add((
        rec: r,
        when: parsed.when,
        hasTime: parsed.hasTime,
      ));
    }
    for (final list in byDay.values) {
      list.sort((a, b) => a.when.compareTo(b.when));
    }

    // DEFAULT to the month grid — it's what "Calendar" implies. Only an explicit
    // variant:"agenda" gives the grouped-by-day list. (Previously the default was
    // agenda, so a Calendar without a variant silently rendered as a second list —
    // a footgun that produced redundant two-list screens.)
    if (node['variant'] != 'agenda') {
      // table_calendar-backed month grid: swipe between months, per-day marker
      // dots, tap a day to reveal its events. Falls back to the hand-built agenda
      // list for any day with no selection. Self-contained widget so its
      // selected/focused-day state lives outside the stateless render tree.
      return _CalendarMonthView(
        tok: t(context),
        byDay: byDay,
        undated: undated,
        titleKey: titleKey,
        subtitleKey: subtitleKey,
        actionId: actionId,
        onAction: onAction,
        cellText: _calText,
      );
    }
    return _calendarAgenda(
      context,
      byDay,
      undated,
      titleKey,
      subtitleKey,
      actionId,
    );
  }

  Widget _calendarEvent(
    BuildContext context,
    _CalEvent ev,
    String titleKey,
    String? subtitleKey,
    String? actionId,
  ) {
    final tok = t(context);
    final record = ev.rec;
    final title = _calText(record, titleKey);
    final subtitle = subtitleKey == null ? '' : _calText(record, subtitleKey);
    final timeLabel = ev.hasTime ? _RenderNode._fmtTime(ev.when) : '';
    final row = Container(
      width: double.infinity,
      padding: tok.padSymmetric(h: 'snug', v: 'tight'),
      margin: EdgeInsets.only(bottom: tok.space('xtight')),
      decoration: BoxDecoration(
        color: tok.surfaceAlt,
        borderRadius: tok.brFor('control'),
        border: Border(left: BorderSide(color: tok.accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (timeLabel.isNotEmpty) ...[
                Text(
                  timeLabel,
                  style: tok.bodyStyle('xs', weight: 'bold', color: tok.accentInk),
                ),
                SizedBox(width: tok.space('tight')),
              ],
              Expanded(
                child: Text(
                  title,
                  style: tok.bodyStyle(
                    'sm',
                    weight: 'medium',
                    color: tok.textStrong,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              style: tok.bodyStyle('xs', color: tok.textMuted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
    if (actionId == null) return row;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#evt/${record['id']}',
      onTap: () => onAction?.call(actionId, Map<String, dynamic>.from(record)),
      builder: (pressed, hovered) =>
          Opacity(opacity: pressed ? 0.7 : 1, child: row),
    );
  }

  Widget _calendarAgenda(
    BuildContext context,
    Map<DateTime, List<_CalEvent>> byDay,
    List<Map> undated,
    String titleKey,
    String? subtitleKey,
    String? actionId,
  ) {
    if (byDay.isEmpty && undated.isEmpty) return _calendarEmpty(context);

    final today = rendererNow(context);
    final todayKey = DateTime(today.year, today.month, today.day);
    final allDays = byDay.keys.toList()..sort();
    final past = allDays.where((d) => d.isBefore(todayKey)).toList();
    final upcoming = allDays.where((d) => !d.isBefore(todayKey)).toList();
    final showPast = ephemeral.get<bool>('$path#showPast', false);

    final blocks = <Widget>[];

    // Past days collapse behind a toggle so the agenda opens on today / what's
    // next, not on stale history.
    if (past.isNotEmpty) {
      final n = past.fold<int>(0, (a, d) => a + byDay[d]!.length);
      blocks.add(
        _agendaToggle(
          context,
          showPast
              ? 'Hide earlier'
              : 'Show $n earlier ${n == 1 ? 'event' : 'events'}',
          () => ephemeral.set('$path#showPast', !showPast),
        ),
      );
      if (showPast) {
        for (final day in past) {
          _appendAgendaDay(
            context,
            blocks,
            day,
            byDay[day]!,
            todayKey,
            titleKey,
            subtitleKey,
            actionId,
          );
        }
      }
    }

    for (final day in upcoming) {
      _appendAgendaDay(
        context,
        blocks,
        day,
        byDay[day]!,
        todayKey,
        titleKey,
        subtitleKey,
        actionId,
      );
    }

    // Undated records surface at the bottom rather than disappearing.
    if (undated.isNotEmpty) {
      blocks.add(_agendaHeader(context, 'No date'));
      for (final r in undated) {
        blocks.add(
          _calendarEvent(
            context,
            (rec: r, when: todayKey, hasTime: false),
            titleKey,
            subtitleKey,
            actionId,
          ),
        );
      }
    }

    return _contentColumn(context, blocks);
  }

  void _appendAgendaDay(
    BuildContext context,
    List<Widget> blocks,
    DateTime day,
    List<_CalEvent> events,
    DateTime todayKey,
    String titleKey,
    String? subtitleKey,
    String? actionId,
  ) {
    final tok = t(context);
    final isToday = day == todayKey;
    blocks.add(
      Padding(
        padding: EdgeInsets.only(
          top: blocks.isEmpty ? 0 : tok.space('normal'),
          bottom: tok.space('tight'),
        ),
        child: Row(
          children: [
            Text(
              '${_RenderNode._weekdayShort[day.weekday - 1]}, ${_RenderNode._monthNames[day.month - 1].substring(0, 3)} ${day.day}',
              style: tok.bodyStyle(
                'sm',
                weight: 'bold',
                color: isToday ? tok.accentInk : tok.textMuted,
              ),
            ),
            if (isToday) ...[
              SizedBox(width: tok.space('tight')),
              Container(
                padding: tok.padSymmetric(h: 'tight', v: 'xtight'),
                decoration: BoxDecoration(
                  color: tok.accentSoft,
                  borderRadius: tok.brFor('pill'),
                ),
                child: Text(
                  'Today',
                  style: tok.bodyStyle('xs', weight: 'bold', color: tok.accentInk),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    for (final ev in events) {
      blocks.add(_calendarEvent(context, ev, titleKey, subtitleKey, actionId));
    }
  }

  Widget _agendaHeader(BuildContext context, String label) {
    final tok = t(context);
    return Padding(
      padding: EdgeInsets.only(
        top: tok.space('normal'),
        bottom: tok.space('tight'),
      ),
      child: Text(
        label,
        style: tok.bodyStyle('sm', weight: 'bold', color: tok.textFaint),
      ),
    );
  }

  Widget _agendaToggle(BuildContext context, String label, VoidCallback onTap) {
    final tok = t(context);
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: InkWell(
        onTap: onTap,
        borderRadius: tok.brFor('control'),
        child: Padding(
          padding: tok.padSymmetric(h: 'tight', v: 'xtight'),
          child: Text(
            label,
            style: tok.bodyStyle('xs', weight: 'bold', color: tok.accentInk),
          ),
        ),
      ),
    );
  }


  Widget _calendarEmpty(BuildContext context) {
    final tok = t(context);
    return Container(
      width: double.infinity,
      padding: tok.pad('normal'),
      alignment: Alignment.center,
      child: Text(
        'No scheduled items',
        style: tok.bodyStyle('sm', color: tok.textFaint),
      ),
    );
  }

  // ==========================================================================
  // DATA DISPLAY (extended batch)
  // ==========================================================================

  Widget _list(BuildContext context) {
    final tok = t(context);
    final data = _shapeRows(
      StateResolver.resolveList(node['data_source'], state),
    );
    final iterator = node['iterator'] as String? ?? 'item';
    final template = node['template'];
    // variant:"grouped" — one card, flat rows. Rows sit flush by default
    // (that's the point of the form), but an explicit gap still wins.
    final grouped = node['variant'] == 'grouped';
    final gap = tok.space(node['gap'] as String? ?? (grouped ? 'none' : 'snug'));

    if (template is! Map) return const SizedBox.shrink();
    if (data.isEmpty) {
      // Loading beats empty: shimmer rows while the source is still landing.
      if (_pendingSource(context, node['data_source'])) {
        return _skeletonRows(t(context));
      }
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    // A List lays out vertically (default) or horizontally (direction:
    // "horizontal" — strips/carousels, usually inside a scrolling parent).
    // "row" is Flex's word for the same thing, and a List written with it
    // stacked its choices instead (MANUAL-LIFECYCLE-AUDIT F53).
    final horizontal = node['direction'] == 'horizontal' || node['direction'] == 'row';
    // Optional per-row gestures (vertical lists only):
    //   swipe_action  — swipe a row away to fire this action with the row's id
    //                   (wire it to an array_remove). Rows need a stable "id".
    //   reorder_action — drag to reorder; fires this action with {from, to}
    //                    index payload (wire it to an array_reorder).
    final swipeAction = horizontal ? null : node['swipe_action'] as String?;
    // Drag-to-reorder fires {from, to} INDICES against the source array, so it
    // is meaningless over a node-level where/sort view — the indices the user
    // drags are not the indices the action would move. Manual ordering and an
    // author-declared ordering are mutually exclusive intents; the declared one
    // wins and the gesture is withdrawn rather than left to corrupt the array.
    // (Swipe/tap stay: they are id-keyed and correct under any reshaping.)
    final reorderAction = (horizontal || node['sort'] != null || node['where'] != null)
        ? null
        : node['reorder_action'] as String?;

    // In edit mode, a list bound to a top-level $state key becomes row-editable
    // (see below). Computed EARLY because data controls must be bypassed while
    // rows are mutated by index.
    // Edit-mode row CRUD is offered when the owner is in edit mode and the author
    // hasn't opted out with "editable": false. The write TARGET depends on the
    // source:
    //   • a real durable $state array   -> edit/add/delete that array by index
    //   • a collection-backed key       -> collection ops
    //   • a FILTER/SORT derived view     -> edit/delete THROUGH to the derivation's
    //       source array, matched by row id (the view is customizable, no glitch;
    //       "add" is omitted since a blank row has no defined place in a filtered
    //       view). See DerivedScope.
    //   • an AGGREGATION derived view    -> read-only (no source row to write).
    final dsKey =
        (node['editable'] != false &&
            EditScope.of(context) &&
            _hostViewer(state))
        ? _stateOwnerKey(node['data_source'])
        : null;
    final derivedMap = DerivedScope.of(context);
    final isDerived = dsKey != null && derivedMap.containsKey(dsKey);
    // The durable target to edit: for a non-derived key, the key itself; for a
    // filter/sort derived view, the derivation's SOURCE (null for aggregations,
    // which stay read-only).
    final effectiveKey = isDerived ? derivedMap[dsKey] : dsKey;
    // A collection-backed target uses id-keyed collection ops; anything else is
    // a plain $state array (written whole).
    final collName = effectiveKey != null
        ? CollectionScope.of(context)[effectiveKey]
        : null;
    final arrKey = (effectiveKey != null && collName == null)
        ? effectiveKey
        : null;
    // A filtered/sorted view of a plain array writes by row id, since the view
    // index doesn't map to the source array position. (Collection ops are always
    // id-keyed, so they need no special-casing.)
    //
    // A node-level `where`/`sort` makes the list EXACTLY that kind of view even
    // though data_source still names the real key — so it takes the same id-keyed
    // path. Without this, row 0 of a newest-first view would be written back to
    // index 0 of the underlying array: silent edits to the wrong record, which is
    // the worst outcome an Edit-Mode convenience could have.
    final shaped = node['where'] != null || node['sort'] != null;
    final byId = (isDerived || shaped) && arrKey != null;
    final rowsEditable = collName != null || arrKey != null;

    // DATA CONTROLS — renderer-owned search / filter chips / pagination:
    //   "searchable": true          — substring search across the row's fields
    //   "filter": {"key": "<field>"} — chips derived from the DATA (an "All"
    //                                  chip plus each distinct value — options
    //                                  can never mismatch the rows)
    //   "paginate": N               — N rows per page with a pager bar
    // Pure per-client view state (never synced), exactly like Table sort.
    // Disabled when rows are mutated BY INDEX (drag-reorder, edit-mode row
    // editing) since a sliced view would desync indices; swipe/tap actions
    // are id-keyed and stay correct under any slicing.
    final controlsOn = !horizontal && reorderAction == null && !rowsEditable;
    final searchable = controlsOn && node['searchable'] == true;
    final filterFacets = controlsOn
        ? _filterFacetsOf(node['filter'])
        : const <_FilterFacet>[];
    final perPage = controlsOn ? _optInt(node['paginate']) : null;

    var view = data;
    if (searchable) {
      view = _rowsMatchingQuery(view, ephemeral.get<String>('$path#q', ''));
    }
    // The searched-but-unfiltered rows, kept so each facet can offer only the
    // values the OTHER facets still allow (below).
    final searched = view;
    String facetSel(_FilterFacet f) =>
        ephemeral.get<String>('$path#fv/${f.key}', '');
    for (final f in filterFacets) {
      final sel = facetSel(f);
      if (sel.isNotEmpty) {
        view = view
            .where((r) => r is Map && '${r[f.key] ?? ''}' == sel)
            .toList();
      }
    }
    var pageCount = 1;
    var page = 0;
    if (perPage != null && perPage > 0 && view.length > perPage) {
      pageCount = (view.length / perPage).ceil();
      page = ephemeral.get<int>('$path#pg', 0).clamp(0, pageCount - 1);
      view = view.sublist(
        page * perPage,
        math.min((page + 1) * perPage, view.length),
      );
    }
    // COMPACT TILES — a template that is just a small cell (avatar/icon + a
    // label) packs several-across in a narrow column instead of eating a
    // full-width row each. Decided here because it also raises the overflow
    // cap: a 3-wide grid can show far more before it needs collapsing.
    final compactTiles = !horizontal && _compactTileTemplate(template);

    // OVERFLOW CAP — renderer-owned. Past the cap a list shows its first rows
    // plus a "Show all N" toggle instead of an endless column, and the page
    // stays navigable no matter how much data lands in it. Pure device-local
    // visual state (EphemeralStore, '$path#more'), never synced and with no
    // path the AST can name — the same contract as the search/filter/sort
    // controls above and as the auto-columns reflow (SPEC_auto_columns §1).
    //
    // Off when: the author declared their own paging (`paginate` wins — one
    // overflow mechanism per list); rows are mutated BY INDEX (reorder /
    // edit-mode row CRUD desync against a sliced view, exactly as for the
    // controls above); or the owner is in Edit Mode, where the canvas must
    // show everything it will publish.
    final autoCollapse =
        !horizontal &&
        perPage == null &&
        reorderAction == null &&
        !rowsEditable &&
        !EditScope.of(context);
    final overflowCap = compactTiles ? _RenderNode._tileOverflowCap : _RenderNode._rowOverflowCap;
    final overflowing =
        autoCollapse && view.length > overflowCap + _RenderNode._overflowSlack;
    final expanded = overflowing && ephemeral.get<bool>('$path#more', false);
    final hiddenCount = overflowing && !expanded
        ? view.length - overflowCap
        : 0;
    if (hiddenCount > 0) view = view.sublist(0, overflowCap);

    final hasControls = searchable || filterFacets.isNotEmpty || pageCount > 1;

    String rowId(int i) => (view[i] is Map && (view[i] as Map)['id'] != null)
        ? '${(view[i] as Map)['id']}'
        : '$path/$iterator[$i]';

    // DEFAULT ENTRANCE — rows fade-up with a light stagger on first mount.
    // Renderer-owned micro-polish: zero AST involvement, so it costs the
    // generator nothing and every list gets it. The Animate is KEYED per row
    // id, so ordinary data rebuilds never replay it (same mechanism as
    // _applyAnimate); a newly inserted row animates in. Off in Edit Mode
    // (stable canvas), under OS reduce-motion, and when the author declared
    // an explicit "animate" on the list or its template (author intent wins —
    // and no double motion). Stagger is capped so long lists settle fast.
    final animateRows =
        !EditScope.of(context) &&
        !MediaQuery.of(context).disableAnimations &&
        node['animate'] == null &&
        template['animate'] == null;

    // WHO HAS TAKEN WHAT ([withClaimFields]): a claim list's rows carry the
    // platform's read of their sign-ups – for drawing only; every write and
    // gesture below still reads the stored row (`view`).
    final listKey = node['data_source'] is String ? '${node['data_source']}'.replaceFirst(r'$state.', '') : '';
    final pageState = state[r'$state'] is Map ? Map<String, dynamic>.from(state[r'$state'] as Map) : const <String, dynamic>{};
    final ctx = state[r'$context'];
    final shown = withClaimFields(view, listKey, ClaimsScope.of(context), pageState, event: ctx is Map && ctx['event'] is Map ? ctx['event'] as Map : null);

    // Inject the current row under BOTH $item and the declared iterator name
    // (e.g. iterator:"post" -> $post). Templates may reference either.
    Widget buildRow(int i) {
      final rowState = Map<String, dynamic>.from(state);
      // A SCALAR row is injected RAW. It used to be wrapped as {'value': row},
      // which made a plain string array — the shape an llm_prompt schema of
      // ["string"] returns, and the shape any bare list of names/tags has —
      // render as the literal text "{value: 1 whole chicken, about 4 pounds}":
      // $item resolved to the wrapper map and Text interpolated its toString().
      //
      // StateResolver already handles a raw scalar root ("Root present but not
      // a map … if the path is just the root, return it"), so the wrapper was
      // hiding a case the resolver was built for. `$item.value` still works via
      // _deepGet's scalar clause, and rowId/swipe/reorder read view[i] directly
      // rather than this map, so identity and gestures are untouched.
      final rowValue = shown[i] is Map
          ? Map<String, dynamic>.from(shown[i] as Map)
          : shown[i];
      rowState['\$item'] = rowValue;
      rowState['\$$iterator'] = rowValue;
      Widget row = _RenderNode(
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
      );
      row = _pendingWrap(
        context,
        row,
        view[i] is Map ? (view[i] as Map)['id'] : null,
      );
      if (animateRows) {
        final d = Duration(milliseconds: 45 * math.min(i, 8));
        const dur = Duration(milliseconds: 300);
        const curve = Curves.easeOutCubic;
        row = Animate(
          key: ValueKey('rowanim:${rowId(i)}'),
          effects: [
            FadeEffect(delay: d, duration: dur, curve: curve),
            SlideEffect(
              begin: const Offset(0, 0.05),
              end: Offset.zero,
              delay: d,
              duration: dur,
              curve: curve,
            ),
          ],
          child: row,
        );
      }
      return row;
    }

    // DRAG-REORDER: a ReorderableListView that fires reorder_action with the
    // {from, to} indices. shrinkWrap + non-scrolling physics since the app's
    // Page already scrolls. (Data controls are off here, so view == data and
    // the reported indices match the source array.)
    if (reorderAction != null) {
      return ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: view.length,
        itemBuilder: (context, i) {
          Widget row = buildRow(i);
          if (swipeAction != null) {
            row = _swipeRow(context, tok, row, swipeAction, rowId(i));
          }
          return Padding(
            key: ValueKey('reorder:${rowId(i)}'),
            padding: EdgeInsets.only(bottom: i < view.length - 1 ? gap : 0),
            child: row,
          );
        },
        onReorder: (oldIndex, newIndex) {
          // Flutter reports newIndex as if the dragged item were still present.
          if (newIndex > oldIndex) newIndex -= 1;
          onAction?.call(reorderAction, {'from': oldIndex, 'to': newIndex});
        },
      );
    }

    // RESPONSIVE REFLOW: on a wide viewport, a vertical list of card-like rows
    // lays out as a multi-column grid, filling the desktop frame instead of a
    // tall single column; it collapses back to one column on phone/half-screen.
    // Off for reorder/swipe/edit-mode (index-stable single column) and for
    // text-ish templates (KeyValue, plain Text rows) that read best full-width.
    // GROUPED ROWS ("group_by": a row field – a menu's course, a kit list's
    // kind): each group under its own small heading, the groups in the order
    // they first appear and the rows in theirs, so a dish added at the end
    // still lands under its course. Every row keeps its own index for the
    // host's edits; only the drawing order changes.
    final groupBy = !horizontal && node['group_by'] is String ? node['group_by'] as String : null;
    String groupOf(int i) => view[i] is Map ? '${(view[i] as Map)[groupBy] ?? ''}'.trim() : '';
    final order = [for (var i = 0; i < view.length; i++) i];
    if (groupBy != null) {
      final firstSeen = <String, int>{};
      for (final i in order) {
        firstSeen.putIfAbsent(groupOf(i), () => firstSeen.length);
      }
      order.sort((a, b) {
        final c = firstSeen[groupOf(a)]!.compareTo(firstSeen[groupOf(b)]!);
        return c != 0 ? c : a.compareTo(b);
      });
    }

    final canReflow =
        groupBy == null &&
        !horizontal &&
        !rowsEditable &&
        swipeAction == null &&
        view.length >= 2 &&
        _reflowableTemplate(template) &&
        // Compact tiles pack at ANY width — a roster of avatar chips reads far
        // better 3-across inside a 460px auto-columns column than as 21
        // full-width cards, and _reflowGrid measures the real space anyway so
        // it self-limits to one column when there genuinely isn't room. Richer
        // cells still need a genuinely wide viewport before they reflow.
        (compactTiles || isWide(context));

    // In edit mode (rowsEditable), each row gets a delete + RowEditScope + an
    // "Add" button. Collection-backed sources route through collection ops; base
    // $state arrays are owner-written whole. Owner-only.
    final rows = <Widget>[];
    if (canReflow) {
      rows.add(
        _reflowGrid(
          context,
          view.length,
          gap,
          buildRow,
          minCell: compactTiles ? 150 : kCardMinCell,
          maxCols: compactTiles ? 6 : 3,
        ),
      );
    } else {
      for (var k = 0; k < order.length; k++) {
        final i = order[k];
        if (groupBy != null && groupOf(i).isNotEmpty && (k == 0 || groupOf(i) != groupOf(order[k - 1]))) {
          if (k > 0) rows.add(SizedBox(height: tok.space('normal')));
          rows.add(Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(groupOf(i).toUpperCase(), style: tok.headingStyle('overline', color: tok.accentInk)),
          ));
        }
        Widget row = buildRow(i);
        if (rowsEditable) {
          final rid = rowId(i);
          row = RowEditScope(
            iterator: iterator,
            arrayKey: arrKey,
            collection: collName,
            index: i,
            rowId: rid,
            byId: byId,
            child: _withRowDelete(context, tok, row, () {
              if (collName != null) {
                onAction?.call('__owner_collection_op__', {
                  'op': 'delete',
                  'collection': collName,
                  'id': rid,
                });
              } else if (byId) {
                _rowDeleteById(arrKey!, rid);
              } else {
                _rowDelete(arrKey!, i);
              }
            }),
          );
        } else if (swipeAction != null) {
          row = _swipeRow(context, tok, row, swipeAction, rowId(i));
        }
        rows.add(row);
        if (k < order.length - 1 && gap > 0) {
          rows.add(horizontal ? SizedBox(width: gap) : SizedBox(height: gap));
        }
      }
      // "Add" is offered for whole-array and collection sources, but NOT for a
      // derived (filtered/sorted) view — a blank row has no defined place in a
      // filter, so add belongs on the source list itself. Delete/edit-through
      // still work on the view.
      if (rowsEditable && !horizontal && !isDerived) {
        rows.add(SizedBox(height: gap > 0 ? gap : 8));
        rows.add(
          _addRowButton(context, tok, () {
            if (collName != null) {
              onAction?.call('__owner_collection_op__', {
                'op': 'insert',
                'collection': collName,
                'value': _blankRecordFrom(data),
              });
            } else {
              _rowAdd(arrKey!);
            }
          }),
        );
      }
    }

    if (horizontal) {
      // "fill": spread the cells across the full width (equal Expanded shares)
      // instead of packing them left — for time-zone strips, day strips, week
      // forecasts, any evenly-divided horizontal row. Falls back to the natural,
      // scrollable row when the width is unbounded or too tight to divide.
      if (node['fill'] == true) {
        return LayoutBuilder(
          builder: (context, cons) {
            if (cons.maxWidth.isFinite &&
                view.isNotEmpty &&
                cons.maxWidth >= view.length * 44) {
              return Row(
                children: [
                  for (var i = 0; i < view.length; i++)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: i < view.length - 1 ? gap : 0,
                        ),
                        child: buildRow(i),
                      ),
                    ),
                ],
              );
            }
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _IntrinsicScope(
                child: IntrinsicWidth(
                  child: Row(mainAxisSize: MainAxisSize.min, children: rows),
                ),
              ),
            );
          },
        );
      }
      // A horizontal list SCROLLS when its cells don't fit. This used to return
      // a bare IntrinsicWidth(Row) on the assumption the parent scrolled
      // sideways — but the parent is the page's VERTICAL scroll, so a strip
      // even slightly too wide (a chip row of nine allergens, a day strip on a
      // narrow window) painted Flutter's overflow stripe and clipped the tail
      // of the row, unreachable. The fill:true branch above already had this
      // fallback; the ordinary path never got it.
      //
      // _EdgeFadeHScroll is the same affordance a wide Table uses, so an
      // overflowing strip fades at the edge instead of ending abruptly — the
      // cue that there is more to swipe to.
      return LayoutBuilder(
        builder: (context, c) {
          final strip = _IntrinsicScope(
            child: IntrinsicWidth(
              child: Row(mainAxisSize: MainAxisSize.min, children: rows),
            ),
          );
          if (!c.maxWidth.isFinite) return strip;
          return _EdgeFadeHScroll(child: strip);
        },
      );
    }
    // The overflow toggle rides at the BOTTOM of the rows, below the grid or
    // the last row and above any pager, so "Show all" always sits where the
    // list visually runs out.
    if (overflowing) {
      rows.add(SizedBox(height: gap > 0 ? gap : tok.space('tight')));
      rows.add(_overflowToggle(tok, hiddenCount, expanded));
    }

    if (!hasControls) return _contentColumn(context, rows);

    final children = <Widget>[
      ..._dataControlHeader(
        tok,
        searchable: searchable,
        facets: filterFacets,
        // Each facet's chips come from the rows the OTHER facets (and the
        // search box) still allow, so narrowing by store never leaves a
        // category chip that would return nothing. Same guarantee data-derived
        // chips already gave against the AST, now held across dimensions:
        // a chip is offered only if tapping it shows something.
        valuesFor: (facet) {
          var rows = searched;
          for (final other in filterFacets) {
            if (identical(other, facet)) continue;
            final sel = facetSel(other);
            if (sel.isEmpty) continue;
            rows = rows
                .where((r) => r is Map && '${r[other.key] ?? ''}' == sel)
                .toList();
          }
          final values = <String>[];
          for (final r in rows) {
            if (r is Map && r[facet.key] != null) {
              final v = '${r[facet.key]}';
              if (v.isNotEmpty && !values.contains(v)) values.add(v);
            }
          }
          return values;
        },
        gap: gap > 0 ? gap : tok.space('snug'),
      ),
    ];
    if (view.isEmpty) {
      // Searched/filtered to nothing (raw data is non-empty — that early-
      // returned above). Honest mini-empty rather than a blank surface.
      children.add(
        _inlineEmpty(context, node['empty']) ??
            Padding(
              padding: tok.pad('relaxed'),
              child: Center(
                child: Text(
                  'No matches',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ),
            ),
      );
    } else {
      children.addAll(rows);
    }
    if (pageCount > 1) {
      children.add(SizedBox(height: gap > 0 ? gap : tok.space('tight')));
      children.add(_pagerBar(tok, page, pageCount));
    }
    if (grouped) {
      return _GroupedRowScope(
        child: Container(
          padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
          decoration: BoxDecoration(
            color: tok.surface,
            borderRadius: tok.brFor('card'),
            border: Border.all(color: tok.hairline),
            boxShadow: tok.elevation(1),
          ),
          child: _contentColumn(context, children),
        ),
      );
    }
    return _contentColumn(context, children);
  }

  // ==========================================================================
  // DATA CONTROLS — renderer-owned search / filter chips / pagination, shared
  // by List and Table. Per-client view state (never synced), keyed off the
  // node path: '$path#q' query · '$path#fv/<field>' filter value · '$path#pg'
  // page. The AST cannot read these — if an action must observe the
  // query/filter, authors use the explicit SearchInput/$local pattern instead
  // (same escape hatch as Tabs vs TabView).
  // ==========================================================================

  /// One chip row: the row field it filters on, and the label its reset chip
  /// carries when a list has more than one.
  List<_FilterFacet> _filterFacetsOf(dynamic spec) {
    _FilterFacet? one(dynamic s) {
      if (s is String && s.isNotEmpty) return _FilterFacet(s, null);
      if (s is Map && s['key'] is String && (s['key'] as String).isNotEmpty) {
        final label = s['label'];
        final rawOrder = s['order'];
        return _FilterFacet(
          s['key'] as String,
          label is String ? label : null,
          rawOrder is List ? [for (final v in rawOrder) '$v'] : null,
        );
      }
      return null;
    }

    // A LIST of facets filters on several dimensions at once (store AND
    // category, day AND station). Before this, a second dimension meant
    // wrapping the whole list in a Match and duplicating its template per
    // branch — the shape family-grocery-list shipped, forty lines copied twice
    // so that "All stores" could exist.
    if (spec is List) {
      final out = <_FilterFacet>[];
      for (final s in spec) {
        final f = one(s);
        if (f != null) out.add(f);
      }
      return out;
    }
    final single = one(spec);
    return single == null ? const <_FilterFacet>[] : [single];
  }

  // A COMPACT TILE: a small self-contained cell — an avatar/icon plus a label
  // or two — that reads better packed several-across than as a full-width row.
  // Deliberately STRUCTURAL and conservative: a shallow subtree (≤6 nodes), no
  // per-row action buttons (those need room and a predictable hit target), and
  // none of the heavy types above. Anything richer keeps the full-width
  // treatment, so the failure mode is "no change", never a mangled row.
  bool _compactTileTemplate(dynamic tpl) {
    if (tpl is! Map) return false;
    final acts = tpl['actions'];
    if (acts is List && acts.isNotEmpty) return false;

    var count = 0;
    var ok = true;
    void walk(dynamic n) {
      if (!ok || n is! Map) return;
      if (++count > 6) {
        ok = false;
        return;
      }
      final ty = n['type'];
      if (ty is String && _RenderNode._nonTileTypes.contains(ty)) {
        ok = false;
        return;
      }
      final kids = n['children'];
      if (kids is List) {
        for (final k in kids) {
          walk(k);
        }
      }
      // What a Match draws is in its `cases` and `default`, not `children`.
      // WALK-LOG journey 7: a bring list whose rows became Flex(Match(ListRow)
      // + ReactionBar) read as a 3-node "small cell", packed three-across, and
      // every row lost its name – the ListRow that disqualifies a tile was
      // never looked at.
      final cases = n['cases'];
      if (cases is Map) {
        for (final c in cases.values) {
          walk(c);
        }
      }
      walk(n['default']);
      walk(n['child']);
    }

    walk(tpl);
    return ok && count >= 2;
  }

  // "Show all 21" / "Show less" — the overflow affordance. A quiet, full-width
  // text button rather than a pager: the collapsed state is the default, so
  // the control has to read as an invitation, not as navigation chrome.
  Widget _overflowToggle(DesignTokens tok, int hidden, bool expanded) {
    return TextButton.icon(
      onPressed: () => ephemeral.set('$path#more', !expanded),
      icon: Icon(
        expanded ? Icons.expand_less : Icons.expand_more,
        size: 18,
        color: tok.accentInk,
      ),
      label: Text(
        expanded ? 'Show less' : 'Show all $hidden more',
        style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk),
      ),
      style: TextButton.styleFrom(
        minimumSize: const Size.fromHeight(40),
        shape: RoundedRectangleBorder(borderRadius: tok.brFor('control')),
        backgroundColor: tok.surfaceInset,
      ),
    );
  }

  bool _reflowableTemplate(dynamic tpl) =>
      tpl is Map && !_RenderNode._noReflowTemplateTypes.contains(tpl['type']);

  // Lay [count] rows out as a responsive grid: as many columns as fit at a
  // comfortable min cell width, capped for readability, and a single column
  // when only one fits (phones/half-screen). Cards in the same row share the
  // tallest one's height via [_EqualHeightRow] (a two-pass real-layout row) —
  // equal-height, and crash-safe with LayoutBuilder children, unlike
  // IntrinsicHeight.
  //
  // [minCell]/[maxCols] default to the card treatment (kCardMinCell, 3 across). A
  // compact tile — an avatar plus a name — passes a much smaller cell so a
  // long roster packs several across instead of running down the page.
  Widget _reflowGrid(
    BuildContext context,
    int count,
    double gap,
    Widget Function(int) build, {
    double minCell = kCardMinCell,
    int maxCols = 3,
  }) {
    final g = gap > 0 ? gap : t(context).space('normal');
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth.isFinite
            ? c.maxWidth
            : MediaQuery.of(context).size.width;
        var cols = (w / minCell).floor();
        if (cols < 1) cols = 1;
        if (cols > maxCols) cols = maxCols;
        if (cols <= 1) {
          final col = <Widget>[];
          for (var i = 0; i < count; i++) {
            if (i > 0) col.add(SizedBox(height: g));
            col.add(build(i));
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: col,
          );
        }
        // Chunk into rows of `cols`; each row equalizes cell heights via a
        // two-pass real-layout row (no intrinsic protocol, so LayoutBuilder
        // children survive). A short final row keeps full-column cell widths.
        final gridRows = <Widget>[];
        for (var i = 0; i < count; i += cols) {
          final cells = <Widget>[
            for (var idx = i; idx < i + cols && idx < count; idx++) build(idx),
          ];
          if (gridRows.isNotEmpty) gridRows.add(SizedBox(height: g));
          gridRows.add(
            _EqualHeightRow(spacing: g, columns: cols, children: cells),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: gridRows,
        );
      },
    );
  }

  List<dynamic> _rowsMatchingQuery(List<dynamic> rows, String q) {
    if (q.trim().isEmpty) return rows;
    final needle = q.trim().toLowerCase();
    bool hit(dynamic v) {
      if (v is String) return v.toLowerCase().contains(needle);
      if (v is num || v is bool) return '$v'.toLowerCase().contains(needle);
      return false;
    }

    return rows.where((row) {
      if (row is Map) return row.values.any(hit);
      return hit(row);
    }).toList();
  }

  List<Widget> _dataControlHeader(
    DesignTokens tok, {
    required bool searchable,
    required List<_FilterFacet> facets,
    required List<String> Function(_FilterFacet) valuesFor,
    required double gap,
  }) {
    final out = <Widget>[];
    if (searchable) {
      out.add(_searchBox(tok));
      out.add(SizedBox(height: gap));
    }
    for (final facet in facets) {
      // Chip options come from the DATA itself (distinct values, first-seen
      // order) so they can never mismatch the rows — the failure class
      // FilterIntegrityValidator exists to catch in hand-wired filters.
      final values = valuesFor(facet);
      final order = facet.order;
      if (order != null && order.isNotEmpty) {
        // Declared order for the values that ARE present; unlisted ones keep
        // first-seen order at the end.
        final rank = <String, int>{
          for (var i = 0; i < order.length; i++) order[i]: i,
        };
        final seen = <String, int>{
          for (var i = 0; i < values.length; i++) values[i]: i,
        };
        values.sort((a, b) {
          final ra = rank[a] ?? (order.length + (seen[a] ?? 0));
          final rb = rank[b] ?? (order.length + (seen[b] ?? 0));
          return ra.compareTo(rb);
        });
      }
      // A facet with one distinct value filters nothing: the chip row would be
      // "All" next to the only option. Drop it rather than ship a dead control
      // — UNLESS a selection is live, in which case removing the row would
      // strand the list in a filtered state with no way back to "All".
      if (values.length < 2 &&
          ephemeral.get<String>('$path#fv/${facet.key}', '').isEmpty) {
        continue;
      }
      out.add(_filterChipsBar(tok, facet, values, multi: facets.length > 1));
      out.add(SizedBox(height: gap));
    }
    return out;
  }

  Widget _searchBox(DesignTokens tok, {String hint = 'Search…'}) {
    final q = ephemeral.get<String>('$path#q', '');
    OutlineInputBorder ob(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: tok.brFor('control'),
      borderSide: BorderSide(color: c, width: w),
    );
    return _BoundTextField(
      syncedValue: q,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: tok.bodyStyle('sm', color: tok.textFaint),
        prefixIcon: Icon(Icons.search, size: 18, color: tok.textFaint),
        suffixIcon: q.isEmpty
            ? null
            : IconButton(
                icon: Icon(Icons.close, size: 16, color: tok.textFaint),
                onPressed: () => ephemeral.set('$path#q', ''),
              ),
        isDense: true,
        filled: true,
        fillColor: tok.surfaceInset,
        contentPadding: tok.padSymmetric(h: 'snug', v: 'tight'),
        border: ob(tok.hairline),
        enabledBorder: ob(tok.hairline),
        focusedBorder: ob(tok.accent, 1.4),
      ),
      keyboardType: TextInputType.text,
      minLines: 1,
      maxLines: 1,
      style: tok.bodyStyle('sm'),
      onChanged: (v) {
        ephemeral.set('$path#q', v);
        ephemeral.set('$path#pg', 0); // new query -> back to the first page
      },
    );
  }

  Widget _filterChipsBar(
    DesignTokens tok,
    _FilterFacet facet,
    List<String> values, {
    required bool multi,
  }) {
    final slot = '$path#fv/${facet.key}';
    final sel = ephemeral.get<String>(slot, '');
    // With one row, a bare "All" is unambiguous. With several stacked, each
    // reset chip has to say WHICH dimension it clears — "All" three times over
    // reads as three copies of the same control.
    final resetLabel = multi ? 'All ${facet.label.toLowerCase()}' : 'All';
    Widget chip(String label, String value) {
      final active = sel == value;
      return InkWell(
        onTap: () {
          ephemeral.set(slot, value);
          ephemeral.set('$path#pg', 0);
        },
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
          decoration: BoxDecoration(
            color: active ? tok.accentSoft : tok.surfaceInset,
            border: Border.all(color: active ? tok.accentStrong : tok.hairline),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: tok.bodyStyle(
              'sm',
              weight: active ? 'semibold' : null,
              color: active ? tok.accentStrong : tok.textMuted,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: tok.space('tight'),
      runSpacing: tok.space('tight'),
      children: [chip(resetLabel, ''), for (final v in values) chip(v, v)],
    );
  }

  Widget _pagerBar(DesignTokens tok, int page, int pageCount) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          icon: const Icon(Icons.chevron_left, size: 20),
          color: page > 0 ? tok.text : tok.textFaint,
          onPressed: page > 0
              ? () => ephemeral.set('$path#pg', page - 1)
              : null,
        ),
        Text(
          '${page + 1} / $pageCount',
          style: tok.bodyStyle('sm', color: tok.textMuted),
        ),
        IconButton(
          icon: const Icon(Icons.chevron_right, size: 20),
          color: page < pageCount - 1 ? tok.text : tok.textFaint,
          onPressed: page < pageCount - 1
              ? () => ephemeral.set('$path#pg', page + 1)
              : null,
        ),
      ],
    );
  }

  // Wrap a row so swiping it right-to-left fires `actionId` with the row id —
  // the declarative swipe-to-delete affordance (pair with an array_remove).
  Widget _swipeRow(
    BuildContext context,
    DesignTokens tok,
    Widget child,
    String actionId,
    String id,
  ) {
    final danger = tok.toneColor('danger');
    // Web and desktop have no reliable swipe gesture (and the row's ✕ was
    // dropped in favor of swipe), so give them a visible delete control instead.
    // Touch phones keep the native swipe-to-dismiss affordance.
    if (kIsWeb || isWide(context)) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: child),
          IconButton(
            icon: Icon(Icons.close, size: 18, color: danger),
            tooltip: 'Remove',
            onPressed: () => onAction?.call(actionId, id),
          ),
        ],
      );
    }
    return Dismissible(
      key: ValueKey('swipe:$id'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: danger.withOpacity(0.14),
          borderRadius: tok.brFor('control'),
        ),
        child: Icon(Icons.delete_outline, color: danger),
      ),
      onDismissed: (_) => onAction?.call(actionId, id),
      child: child,
    );
  }

  /// MediaRow: the canonical editorial story atom — thumbnail + headline + meta.
  /// Used heavily in news/sports layouts. Reads $item fields by convention.
  Widget _mediaRow(BuildContext context) {
    final tok = t(context);
    final image = StateResolver.resolveString(node['image'], state);
    final title = StateResolver.resolveString(node['title'], state);
    final meta = StateResolver.resolveString(node['meta'], state);
    final eyebrow = StateResolver.resolveString(node['eyebrow'], state);
    final actionId = node['action_id'] as String?;
    final payload = _resolvePayload(node['action_payload']);
    final requestedThumb = _optDouble(node['thumb_size']) ?? 88;

    final row = LayoutBuilder(
      builder: (context, constraints) {
        // ADAPTIVE THUMB: an 88px thumbnail in a ~120px rail leaves the text
        // column a sliver that wraps one character per line. Shrink the thumb to
        // at most ~35% of a bounded width, and drop it entirely when even a
        // shrunken thumb would leave the text fewer than ~110px.
        final w = constraints.maxWidth;
        final thumbSize = w.isFinite
            ? math.min(requestedThumb, w * 0.35)
            : requestedThumb;
        final showImage =
            image.isNotEmpty &&
            (!w.isFinite || w - thumbSize - tok.space('snug') >= 110);

        return _safeRow(crossAxisAlignment: CrossAxisAlignment.start, [
          if (showImage) ...[
            ClipRRect(
              borderRadius: tok.brFor('control'),
              child: _netImage(
                image,
                width: thumbSize,
                height: thumbSize,
                fit: BoxFit.cover,
                placeholder: Container(
                  width: thumbSize,
                  height: thumbSize,
                  color: tok.surfaceInset,
                ),
                error: Container(
                  width: thumbSize,
                  height: thumbSize,
                  color: tok.surfaceInset,
                ),
              ),
            ),
            SizedBox(width: tok.space('snug')),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (eyebrow.isNotEmpty)
                  Text(
                    eyebrow.toUpperCase(),
                    style: tok.headingStyle('overline', color: tok.accentInk),
                  ),
                if (eyebrow.isNotEmpty) SizedBox(height: tok.space('xtight')),
                Text(
                  title,
                  style: roleStyle(TextRole.rowTitle, tokens: tok),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                if (meta.isNotEmpty) ...[
                  SizedBox(height: tok.space('xtight')),
                  Text(meta, style: roleStyle(TextRole.rowLine, tokens: tok)),
                ],
              ],
            ),
          ),
        ]);
      },
    );

    if (actionId == null) return row;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#row',
      onTap: () => onAction?.call(actionId, payload),
      builder: (pressed, hovered) =>
          Opacity(opacity: pressed ? 0.7 : 1, child: row),
    );
  }

  // ==========================================================================
  // VOICE RECORDER — in-app audio capture. Records (≤60s), uploads via the host
  // (build-scoped presign, for the per-app quota), then fires action_id with
  // {url, duration, mime} so the app can array_push the clip into a collection.
  // Purely an INPUT: it owns no data, it just hands the hosted URL to an action.
  // ==========================================================================
  Widget _voiceRecorder(BuildContext context) {
    final tok = t(context);
    final actionId = node['action_id'] as String?;
    final label = StateResolver.resolveString(node['label'], state);
    // Hard cap 60s regardless of what the AST asks for. (.clamp on int returns
    // num, so coerce back to int for the widget's int field.)
    final maxSeconds = (_optDouble(node['max_seconds'])?.round() ?? 60)
        .clamp(5, 60)
        .toInt();

    if (onUploadAudio == null || actionId == null) {
      return Container(
        padding: tok.pad('snug'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('control'),
        ),
        child: Text(
          "Voice recording isn't available here.",
          style: tok.bodyStyle('sm', color: tok.textMuted),
        ),
      );
    }

    return _VoiceRecorderView(
      tok: tok,
      label: label.isEmpty ? 'Record' : label,
      maxSeconds: maxSeconds,
      onUploadAudio: onUploadAudio!,
      onDone: (payload) => onAction?.call(actionId, payload),
    );
  }
}
