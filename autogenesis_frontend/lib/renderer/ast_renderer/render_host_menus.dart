part of '../ast_renderer.dart';

// Host list editor, period selector, menu, filter bar, toolbar, split view, attachments, wizard, slot picker.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _HostMenuBuilders on _RenderNode {

  // ==========================================================================
  // AGENDA — a schedule grouped by DAY: date headers with a time gutter and a
  // card per entry (optional photo, else a tone stripe). The "what's coming up"
  // / itinerary / meal-plan / shift view. data_source: [{date, time?, title,
  // subtitle?, image?, tone?}]. "date" drives grouping + order; tapping fires
  // action_id with the item. (Use Calendar for a month grid; Agenda for the
  // linear day-by-day list.) Fully token-driven; every field optional.
  // ==========================================================================
  // ==========================================================================
  // HOST LIST EDITOR (CRUD-PLAN §4D) — a host adds, changes and removes the
  // rows of a host-decided list on the normal page: an Agenda's schedule, a
  // Checklist's items, a SlotBoard's slots, a DatePoll's candidate dates.
  //
  // Renderer-owned and page-agnostic: the page authors nothing. The panel
  // opens under the block (so it re-renders from live state after every
  // write), draws exactly the columns `kHostListColumns` names, and sends the
  // reserved `__host_list_op__` intent addressed by the block's nid. The
  // server (`Autogenesis.HostEditors`, the `host_list_op` channel event)
  // re-derives which list and which columns from the block, host-gates it,
  // and refuses anything else — this is convenience, that is the guard.
  // ==========================================================================

  Widget _withHostList(BuildContext context, Widget child) {
    final type = '${node['type']}';
    final spec = kHostListColumns[type];
    final nid = '${node['nid'] ?? ''}';
    final src = node[type == 'DatePoll' ? 'options' : 'data_source'];
    final key = src is String && src.startsWith(r'$state.') ? src.substring(7) : '';
    // A block the page already gives the hosts their own controls for keeps
    // them: a SlotBoard wired with an add row, a booking-only SlotBoard (the
    // hosts manage slots in its manage view), or any list a host-gated page
    // action already writes.
    //
    // IN MAKE IT YOURS IT IS ALWAYS THERE (WALK-LOG Journeys 37–38): a
    // schedule or a seating plan added by hand arrived empty and nothing in
    // Make it yours could fill it – the page's own controls don't run while
    // editing, and Edit list was hidden there because it wrote live. Its
    // changes wait for Save now, like the rest of the page (`Draft.list_ops`).
    final editing = EditScope.of(context);
    final ownManage = !editing &&
        ((type == 'SlotBoard' && (node['add_action'] != null || node['mode'] == 'book')) ||
            HostAuthoredScope.of(context).contains(key));
    if (spec == null ||
        nid.isEmpty ||
        key.isEmpty ||
        key.contains('.') ||
        ownManage ||
        onAction == null ||
        !_hostViewer(state)) {
      return child;
    }

    final openKey = '$path#hostlist';
    final open = ephemeral.get<bool>(openKey, false);
    final tok = t(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        child,
        if (!open)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: tok.textMuted,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => ephemeral.set(openKey, true),
              icon: const Icon(Icons.edit_outlined, size: 15),
              label: Text(type == 'DatePoll' ? 'Edit dates' : 'Edit list'),
            ),
          )
        else
          _hostListPanel(context, type, spec, nid, key, () {
            ephemeral.clearPrefix('$path#hl');
            ephemeral.set(openKey, false);
          }, waitsForSave: editing),
      ],
    );
  }

  Widget _hostListPanel(
    BuildContext context,
    String type,
    List<(String?, String, String, String)> spec,
    String nid,
    String key,
    VoidCallback onDone, {
    bool waitsForSave = false,
  }) {
    final tok = t(context);
    final scalar = type == 'DatePoll';
    final cols = [
      for (final c in spec)
        (
          key: (c.$1 != null && node[c.$1] is String && (node[c.$1] as String).isNotEmpty)
              ? node[c.$1] as String
              : c.$2,
          kind: c.$3,
          label: c.$4,
        ),
    ];
    final rows = StateResolver.resolveList('\$state.$key', state);
    final editingKey = '$path#hl_editing';
    final editing = ephemeral.get<String>(editingKey, '');

    String draftKey(String rowId, String col) => '$path#hl/$rowId/$col';
    String draft(String rowId, String col) => ephemeral.get<String>(draftKey(rowId, col), '');

    void send(Map<String, dynamic> p) => onAction?.call('__host_list_op__', {'nid': nid, ...p});

    // A Checklist row may name its text label, title, text or name (the
    // component reads the first present); an edit writes to the one it has.
    String columnFor(Map row, String col) {
      if (type != 'Checklist' || col != 'label') return col;
      for (final k in const ['label', 'title', 'text', 'name']) {
        if (row.containsKey(k)) return k;
      }
      return col;
    }

    String show(dynamic v, String kind) {
      final s = '${v ?? ''}';
      if (s.isEmpty) return '';
      if (kind == 'date') return Formatters.apply(s, 'date:long');
      if (kind == 'datetime') {
        return '${Formatters.apply(s, 'date:long')} · ${Formatters.apply(s, 'date:time')}';
      }
      return s;
    }

    String summary(dynamic row) {
      // MULTIDAY-PLAN §5: a candidate can be a run of days ("first/last"),
      // said the way the poll itself says it.
      if (scalar) return '$row'.contains('/') ? _DatePollView.labelFor('$row') : show(row, 'date');
      if (row is! Map) return '$row';
      final parts = <String>[
        for (final c in cols)
          if (show(row[columnFor(row, c.key)], c.kind).isNotEmpty) show(row[columnFor(row, c.key)], c.kind),
      ];
      return parts.join(' – ');
    }

    Future<void> pickDate(String rowId, String col, bool withTime) async {
      final now = DateTime.now();
      final existing = DateTime.tryParse(draft(rowId, col));
      final day = await showDatePicker(
        context: context,
        initialDate: existing ?? now,
        firstDate: DateTime(now.year - 1),
        lastDate: DateTime(now.year + 5),
      );
      if (day == null) return;
      var value = '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
      if (withTime && context.mounted) {
        final time = await showTimePicker(
          context: context,
          initialTime: existing != null ? TimeOfDay.fromDateTime(existing) : const TimeOfDay(hour: 19, minute: 0),
        );
        if (time != null) {
          value = '${value}T${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
        }
      }
      ephemeral.set(draftKey(rowId, col), value);
    }

    Widget inputFor(String rowId, ({String key, String kind, String label}) c) {
      if (c.kind == 'date' || c.kind == 'datetime') {
        final v = draft(rowId, c.key);
        return OutlinedButton.icon(
          onPressed: () => pickDate(rowId, c.key, c.kind == 'datetime'),
          icon: const Icon(Icons.event_outlined, size: 16),
          label: Text(v.isEmpty ? c.label : show(v, c.kind)),
        );
      }
      return _BoundTextField(
        syncedValue: draft(rowId, c.key),
        onChanged: (v) => ephemeral.set(draftKey(rowId, c.key), v),
        decoration: Variants.inputDecoration(tok, placeholder: c.label),
        style: tok.bodyStyle('md'),
        keyboardType: c.kind == 'number' ? TextInputType.number : TextInputType.text,
        minLines: 1,
        maxLines: 1,
      );
    }

    // A number column goes up as a number (a table's seats), never "8".
    dynamic valueOf(({String key, String kind, String label}) c, String raw) =>
        c.kind == 'number' ? (int.tryParse(raw) ?? raw) : raw;

    Map<String, dynamic> collect(String rowId) => {
          for (final c in cols)
            if (draft(rowId, c.key).trim().isNotEmpty) c.key: valueOf(c, draft(rowId, c.key).trim()),
        };

    Widget rowView(dynamic row, int i) {
      final id = scalar ? '$row' : (row is Map ? '${row['id'] ?? ''}' : '');
      if (id.isEmpty) return const SizedBox.shrink();
      final isEditing = !scalar && editing == id;

      if (isEditing && row is Map) {
        return Padding(
          padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final c in cols) ...[
                inputFor(id, c),
                SizedBox(height: tok.space('xtight')),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => ephemeral.set(editingKey, ''),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: tok.accent),
                    onPressed: () {
                      final fields = <String, dynamic>{
                        for (final e in collect(id).entries) columnFor(row, e.key): e.value,
                      };
                      if (fields.isEmpty) return;
                      send({'op': 'update', 'id': id, 'fields': fields});
                      ephemeral.set(editingKey, '');
                    },
                    child: const Text('Save'),
                  ),
                ],
              ),
            ],
          ),
        );
      }

      return Row(
        children: [
          Expanded(child: Text(summary(row), style: tok.bodyStyle('md'))),
          if (!scalar)
            IconButton(
              tooltip: 'Edit',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.edit_outlined, size: 17, color: tok.textMuted),
              onPressed: () {
                if (row is! Map) return;
                for (final c in cols) {
                  ephemeral.set(draftKey(id, c.key), '${row[columnFor(row, c.key)] ?? ''}');
                }
                ephemeral.set(editingKey, id);
              },
            ),
          IconButton(
            tooltip: 'Remove',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline, size: 17, color: tok.textMuted),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: tok.surface,
                  surfaceTintColor: Colors.transparent,
                  title: const Text('Remove this?'),
                  content: Text(summary(row)),
                  actions: [
                    TextButton(style: eventPanelLinkStyle(tok), onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep')),
                    FilledButton(style: eventPanelDangerStyle(), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Remove')),
                  ],
                ),
              );
              if (ok != true) return;
              send(scalar ? {'op': 'remove', 'value': id} : {'op': 'remove', 'id': id});
            },
          ),
        ],
      );
    }

    const addId = '_new';

    // MULTIDAY-PLAN §5 — THE GROUP PICKS A WEEKEND. A DatePoll candidate may be
    // a run of days; the host adds one with the range picker and it goes up as
    // "first/last", the form the server's `date_poll_option/1` reads (and
    // refuses past 62 days, the same ceiling as the event's own span). A poll
    // that says `ranges` is for runs of days, so that is its main button.
    final ranges = scalar && node['ranges'] == true;

    Future<void> addRange() async {
      final now = DateTime.now();
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(now.year, now.month, now.day),
        lastDate: DateTime(now.year + 5),
        helpText: 'Pick the first and last day',
      );
      if (picked == null) return;
      String iso(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final first = iso(picked.start);
      final last = iso(picked.end);
      // A "range" of one day is just that day.
      send({
        'op': 'add',
        'fields': {cols.first.key: first == last ? first : '$first/$last'},
      });
    }

    final addDay = FilledButton.icon(
      style: FilledButton.styleFrom(backgroundColor: tok.accent),
      onPressed: () {
        final fields = collect(addId);
        if (fields.isEmpty) return;
        send({'op': 'add', 'fields': fields});
        ephemeral.clearPrefix('$path#hl/$addId/');
      },
      icon: const Icon(Icons.add, size: 16),
      label: Text(scalar ? 'Add date' : 'Add'),
    );

    return Container(
      margin: EdgeInsets.only(top: tok.space('tight')),
      padding: tok.pad('normal'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  scalar ? 'Dates people can vote on' : 'Edit list',
                  style: tok.bodyStyle('sm', weight: 'semibold', color: tok.textMuted),
                ),
              ),
              TextButton(onPressed: onDone, child: const Text('Done')),
            ],
          ),
          if (waitsForSave)
            Text(
              'Guests see these once you save.',
              key: const ValueKey('host-list-waits'),
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          for (var i = 0; i < rows.length; i++) rowView(rows[i], i),
          Divider(height: tok.space('normal'), color: tok.hairline),
          if (!ranges)
            for (final c in cols) ...[
              inputFor(addId, c),
              SizedBox(height: tok.space('xtight')),
            ],
          // Wrap, not Row: two buttons at 3.1x text on a 320px screen do not
          // fit side by side, and a wrapped second line is fine.
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tok.space('tight'),
            runSpacing: tok.space('xtight'),
            children: [
              if (ranges)
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: tok.accent),
                  onPressed: addRange,
                  icon: const Icon(Icons.date_range, size: 16),
                  label: const Text('Add several days'),
                )
              else if (scalar)
                OutlinedButton.icon(
                  onPressed: addRange,
                  icon: const Icon(Icons.date_range, size: 16),
                  label: const Text('Add several days'),
                ),
              if (!ranges) addDay,
            ],
          ),
        ],
      ),
    );
  }

  Widget _agenda(BuildContext context) {
    final tok = t(context);
    final rows = _shapeRows(
        StateResolver.resolveList(node['data_source'], state),
    ).whereType<Map>().toList();
    if (rows.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final dateKey = node['date_field'] as String? ?? 'date';
    final timeKey = node['time_field'] as String? ?? 'time';
    final titleKey = node['title'] as String? ?? 'title';
    final subKey = node['subtitle'] as String? ?? 'subtitle';
    final imageKey = node['image'] as String? ?? 'image';
    final toneKey = node['tone'] as String? ?? 'tone';
    // ITINERARIES (Sep 2026): a per-row tone by lookup, the same
    // tone_source/tone_map contract every toned component has — here the
    // source is the row field named by "tone" ("status" → {"now":"accent",
    // "done":"neutral"}). A row whose field holds a tone name directly still
    // works; "_default" is the fallback.
    final toneMap = node['tone_map'] is Map ? node['tone_map'] as Map : null;
    final actionId = node['action_id'] as String?;

    // THE HOUR A DAY BEGINS for this schedule (0-12, default 0 = midnight).
    // A night out running 19:30 to 01:00 is ONE night and two calendar dates,
    // and bucketing on the date alone printed a second day header for the last
    // stop. With day_starts_at: 4 everything before 04:00 files under the night
    // before. It changes nothing about the item's own clock. Mirrors the
    // `agenda` pointer's field of the same name, which is what the .ics and the
    // day-before push read — a corpus test pins that a page declaring both
    // gives them the same hour.
    final rawDayStart = node['day_starts_at'];
    final dayStartsAt = (rawDayStart is int
            ? rawDayStart
            : int.tryParse('${rawDayStart ?? 0}') ?? 0)
        .clamp(0, 12);

    // Bucket by local day, preserving a sortable key.
    final buckets = <String, List<Map>>{};
    final order = <String>[];
    for (final r in rows) {
      var dt = DateTime.tryParse('${r[dateKey] ?? ''}');
      if (dt != null && dayStartsAt > 0 && dt.hour < dayStartsAt) {
        dt = dt.subtract(const Duration(days: 1));
      }
      final key = dt != null
          ? '${dt.year.toString().padLeft(4, '0')}-'
                '${dt.month.toString().padLeft(2, '0')}-'
                '${dt.day.toString().padLeft(2, '0')}'
          : 'zzzz';
      buckets
          .putIfAbsent(key, () {
            order.add(key);
            return <Map>[];
          })
          .add(r);
    }
    order.sort();

    const months = [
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
    const wdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    String header(String key) {
      final dt = DateTime.tryParse(key);
      if (dt == null) return 'Scheduled';
      return '${wdays[dt.weekday - 1]}, ${dt.day} ${months[dt.month - 1]}';
    }

    // A SERIES' RUN OF THE NIGHT is the same every round, and its day is the
    // round's – which Next up already says. So one day's schedule on a
    // repeating event prints no date: "THU, 5 NOV" over a monthly cup's
    // schedule was last month's by the next month (walk, Journey 33). A
    // schedule across several days keeps its headers.
    final repeating = StateResolver.resolveString(r'$context.event.lifecycle', state) == 'recurring';
    final undated = repeating && order.length == 1 && order.first != 'zzzz';

    final children = <Widget>[];
    for (final key in order) {
      if (!undated) children.add(
        Padding(
          padding: EdgeInsets.only(
            top: tok.space('normal'),
            bottom: tok.space('tight'),
          ),
          child: Text(
            header(key).toUpperCase(),
            style: tok.bodyStyle('xs', weight: 'bold', color: tok.textMuted),
          ),
        ),
      );
      for (final r in buckets[key]!) {
        final title = StateResolver.resolveString(r[titleKey], state);
        final sub = StateResolver.resolveString(r[subKey], state);
        var time = StateResolver.resolveString(r[timeKey], state);
        // A schedule usually keeps ONE datetime per row ("at", "date" with a
        // clock). The gutter shows a clock for it, never an ISO string: a
        // datetime in the time field is formatted; an empty time field
        // borrows the clock from the date field when it carries one.
        if (time.contains('T') && DateTime.tryParse(time) != null) {
          time = Formatters.apply(time, 'date:time');
        } else if (time.isEmpty) {
          final dateRaw = '${r[dateKey] ?? ''}';
          final dt = dateRaw.contains('T') ? DateTime.tryParse(dateRaw) : null;
          if (dt != null && (dt.hour != 0 || dt.minute != 0)) {
            time = Formatters.apply(dateRaw, 'date:time');
          }
        }
        final img = StateResolver.resolveString(r[imageKey], state);
        final toneRaw = r[toneKey]?.toString() ?? '';
        final mapped = toneMap == null
            ? null
            : (toneMap[toneRaw] ?? toneMap['_default']);
        final tone = mapped is String && mapped.isNotEmpty
            ? mapped
            : (toneRaw.isNotEmpty && toneMap == null ? toneRaw : 'accent');
        final hasImg = img.isNotEmpty && !_RenderNode._isSvgUrl(img);

        final inner = Container(
          decoration: hasImg
              ? BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withOpacity(0.12),
                      Colors.black.withOpacity(0.55),
                    ],
                  ),
                )
              : BoxDecoration(
                  border: Border(
                    left: BorderSide(color: tok.toneColor(tone), width: 4),
                  ),
                ),
          padding: tok.pad('snug'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: tok.bodyStyle(
                  'md',
                  weight: 'semibold',
                  color: hasImg ? Colors.white : tok.textStrong,
                ),
                // A row's words are the plan – "Please be in by 7. Phones on
                // silent, and nobody in the w…" did not open anywhere, so at
                // 390 the detail was lost (WALK-LOG Journey 37, Part 1 #8).
                // A picture row keeps its fixed height and one line.
                maxLines: hasImg ? 1 : 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (sub.isNotEmpty) ...[
                SizedBox(height: tok.space('xtight')),
                Text(
                  sub,
                  style: tok.bodyStyle(
                    'sm',
                    color: hasImg
                        ? Colors.white.withOpacity(0.85)
                        : tok.textMuted,
                  ),
                  maxLines: hasImg ? 1 : 4,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        );

        Widget card = ClipRRect(
          borderRadius: tok.brFor('card'),
          child: Container(
            decoration: BoxDecoration(
              color: hasImg ? tok.surfaceInset : tok.toneSoft(tone),
              image: hasImg
                  ? DecorationImage(
                      image: CachedNetworkImageProvider(img),
                      fit: BoxFit.cover,
                    )
                  : null,
            ),
            child: hasImg ? SizedBox(height: 92, child: inner) : inner,
          ),
        );

        Widget rowW = _safeRow(crossAxisAlignment: CrossAxisAlignment.start, [
          SizedBox(
            width: 56,
            // One line, always: "10:30 AM" broke as "10:30 A / M" in a wide
            // face (WALK-LOG Journey 38, Part 1 #5). A long clock shrinks.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                time,
                maxLines: 1,
                softWrap: false,
                style: tok.bodyStyle(
                  'xs',
                  weight: 'semibold',
                  color: tok.textMuted,
                ),
              ),
            ),
          ),
          Expanded(child: card),
        ]);

        if (actionId != null && actionId.isNotEmpty) {
          // Capture the row content FIRST. `builder: (_, __) => rowW` would
          // close over the `rowW` variable, which is reassigned to this very
          // _Pressable on the next line — so the builder would return the
          // _Pressable itself and recurse forever (a Stack Overflow while
          // building _Pressable). Returning the captured `inner` breaks the loop.
          final inner = rowW;
          rowW = _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#ag${children.length}',
            onTap: () => onAction?.call(actionId, Map<String, dynamic>.from(r)),
            builder: (_, __) => inner,
          );
        }
        children.add(
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('snug')),
            child: rowW,
          ),
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  // ==========================================================================
  // PERIOD SELECTOR — a compact ‹ label › stepper for moving a time window
  // (month, week, day, pay period, sprint, season). Shows "label"; the ‹ / ›
  // buttons fire prev_action / next_action (or action_id with {direction,delta}).
  // Pair with date_add or an index in $state to actually shift the window.
  // ==========================================================================
  Widget _periodSelector(BuildContext context) {
    final tok = t(context);
    final label = StateResolver.resolveString(node['label'], state);
    final prevAction = node['prev_action'] as String?;
    final nextAction = node['next_action'] as String?;
    final actionId = node['action_id'] as String?;
    final icon = node['icon']?.toString();

    void fire(String? specific, String dir, int delta) {
      if (specific != null && specific.isNotEmpty) {
        onAction?.call(specific, _resolvePayload(node['action_payload']));
      } else if (actionId != null && actionId.isNotEmpty) {
        onAction?.call(actionId, {'direction': dir, 'delta': delta});
      }
    }

    Widget arrow(IconData ic, VoidCallback onTap) => InkWell(
      onTap: onTap,
      borderRadius: tok.brFor('control'),
      child: Padding(
        padding: EdgeInsets.all(tok.space('tight')),
        child: Icon(ic, size: 22, color: tok.toneInk('accent')),
      ),
    );

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('tight'),
        vertical: tok.space('xtight'),
      ),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('control'),
        border: Border.all(color: tok.hairline),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          arrow(Icons.chevron_left, () => fire(prevAction, 'prev', -1)),
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null && icon.isNotEmpty) ...[
                  Icon(_iconData(icon), size: 16, color: tok.textMuted),
                  SizedBox(width: tok.space('tight')),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tok.bodyStyle('md', weight: 'semibold'),
                  ),
                ),
              ],
            ),
          ),
          arrow(Icons.chevron_right, () => fire(nextAction, 'next', 1)),
        ],
      ),
    );
  }

  // ==========================================================================
  // MENU — an overflow / dropdown action menu. Trigger is a kebab (⋮) by
  // default, or a labeled pill when "label" is set. "items":[{label, icon?,
  // action_id, action_payload?, tone?}] — each fires its action on select;
  // tone:"danger" colors a destructive item red. The row-kebab / "more actions"
  // / account menu of every enterprise UI.
  // ==========================================================================
  Widget _menu(BuildContext context) {
    final tok = t(context);
    final items = StateResolver.resolveList(
      node['items'],
      state,
    ).whereType<Map>().toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final label = StateResolver.resolveString(node['label'], state);
    final iconName = node['icon']?.toString();

    Widget trigger;
    if (label.isNotEmpty) {
      trigger = Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('tight'),
        ),
        decoration: BoxDecoration(
          border: Border.all(color: tok.border),
          borderRadius: tok.brFor('control'),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (iconName != null && iconName.isNotEmpty) ...[
              Icon(_iconData(iconName), size: 16, color: tok.textMuted),
              SizedBox(width: tok.space('tight')),
            ],
            Text(label, style: tok.bodyStyle('sm', weight: 'semibold')),
            SizedBox(width: tok.space('xtight')),
            Icon(Icons.expand_more, size: 18, color: tok.textMuted),
          ],
        ),
      );
    } else {
      // Default kebab (⋮) uses a literal icon — 'more_vert' has no _iconData
      // case, which used to fall through to Icons.circle (a bare grey dot).
      trigger = (iconName == null || iconName.isEmpty)
          ? Icon(Icons.more_vert, color: tok.textMuted)
          : Icon(_iconData(iconName), color: tok.textMuted);
    }

    return PopupMenuButton<int>(
      tooltip: '',
      color: tok.surface,
      shape: RoundedRectangleBorder(borderRadius: tok.brFor('card')),
      itemBuilder: (_) => [
        for (var i = 0; i < items.length; i++)
          PopupMenuItem<int>(
            value: i,
            child: Row(
              children: [
                if (items[i]['icon'] != null) ...[
                  Icon(
                    _iconData(items[i]['icon'].toString()),
                    size: 18,
                    color: items[i]['tone'] == 'danger'
                        ? tok.toneInk('danger')
                        : tok.textMuted,
                  ),
                  SizedBox(width: tok.space('snug')),
                ],
                Text(
                  StateResolver.resolveString(items[i]['label'], state),
                  style: tok.bodyStyle(
                    'md',
                    color: items[i]['tone'] == 'danger'
                        ? tok.toneInk('danger')
                        : null,
                  ),
                ),
              ],
            ),
          ),
      ],
      onSelected: (i) {
        final it = items[i];
        _applyModalTriggers(it);
        final aid = it['action_id']?.toString();
        if (aid != null && aid.isNotEmpty) {
          onAction?.call(aid, _resolvePayload(it['action_payload']));
        }
      },
      child: trigger,
    );
  }

  // ==========================================================================
  // FILTER BAR — a horizontally scrolling row of facet dropdowns. Each facet
  // writes its picked value to a $local key (and fires an optional action), so a
  // derived_key can filter the list/table on it. The multi-facet filter strip of
  // any list/dashboard. filters:[{bind, label?, options:[{value,label}],
  // action_id?}]. An active facet highlights in the accent.
  // ==========================================================================
  Widget _filterBar(BuildContext context) {
    final tok = t(context);
    final filters = StateResolver.resolveList(
      node['filters'],
      state,
    ).whereType<Map>().toList();
    if (filters.isEmpty) return const SizedBox.shrink();

    Widget facet(Map f) {
      final bind = f['bind']?.toString() ?? '';
      final normalized = StateResolver.normalizeBind(bind);
      final current = bind.isNotEmpty
          ? StateResolver.resolveBindString(bind, state)
          : '';
      final label = StateResolver.resolveString(f['label'], state);
      final opts = StateResolver.resolveList(
        f['options'],
        state,
      ).whereType<Map>().toList();
      final aid = f['action_id']?.toString();
      final has = current.isNotEmpty && current != 'all';

      void write(String? v) {
        onAction?.call('__input_update__', {
          'bind': normalized,
          'value': v ?? '',
        });
        if (aid != null && aid.isNotEmpty) onAction?.call(aid, v);
      }

      return Padding(
        padding: EdgeInsets.only(right: tok.space('tight')),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: tok.space('snug')),
          decoration: BoxDecoration(
            color: has ? tok.accentSoft : tok.surface,
            border: Border.all(color: has ? tok.accent : tok.border),
            borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isDense: true,
              value: opts.any((o) => o['value']?.toString() == current)
                  ? current
                  : null,
              hint: Text(
                label.isEmpty ? 'All' : label,
                style: tok.bodyStyle(
                  'sm',
                  color: has ? tok.toneText('accent') : tok.textMuted,
                ),
              ),
              icon: Icon(
                Icons.expand_more,
                size: 16,
                color: has ? tok.toneText('accent') : tok.textMuted,
              ),
              dropdownColor: tok.surface,
              style: tok.bodyStyle(
                'sm',
                color: has ? tok.toneText('accent') : tok.text,
              ),
              items: [
                for (final o in opts)
                  DropdownMenuItem(
                    value: o['value']?.toString(),
                    child: Text(
                      StateResolver.resolveString(
                        o['label'] ?? o['value'],
                        state,
                      ),
                    ),
                  ),
              ],
              onChanged: write,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        children: [for (final f in filters) facet(f)],
      ),
    );
  }

  // ==========================================================================
  // TOOLBAR — a per-screen contextual header: optional leading icon (back/menu)
  // + title/subtitle + trailing action icons + an optional overflow Menu. The
  // app-bar-inside-the-page for detail screens, editors, dashboards.
  // {leading:{icon,action_id}, title, subtitle?, actions:[{icon,action_id,tone?}],
  //  menu:[{label,action_id,...}]}.
  // ==========================================================================
  Widget _toolbar(BuildContext context) {
    final tok = t(context);
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    final actions = StateResolver.resolveList(
      node['actions'],
      state,
    ).whereType<Map>().toList();
    final leading = node['leading'];

    // `spec` carries the raw action map so a Toolbar icon can also fire the
    // zero-plumbing modal triggers ("opens_modal"/"closes_modal") like every
    // other launcher — previously it wired action_id only, so a modal-only
    // toolbar icon (or a back-affordance that opens a confirm modal) silently
    // no-opped.
    Widget iconBtn(
      String icon,
      String? aid,
      dynamic payload, {
      String tone = 'muted',
      Map? spec,
    }) {
      final hasModal = spec != null && _hasModalTrigger(spec);
      final enabled = (aid != null && aid.isNotEmpty) || hasModal;
      return IconButton(
        icon: Icon(
          _iconData(icon),
          size: 22,
          color: tone == 'muted' ? tok.textMuted : tok.toneInk(tone),
        ),
        onPressed: !enabled
            ? null
            : () {
                if (spec != null) _applyModalTriggers(spec);
                if (aid != null && aid.isNotEmpty) onAction?.call(aid, payload);
              },
      );
    }

    final trailing = <Widget>[
      for (final a in actions)
        iconBtn(
          a['icon']?.toString() ?? 'circle',
          a['action_id']?.toString(),
          _resolvePayload(a['action_payload']),
          tone: a['tone']?.toString() ?? 'muted',
          spec: a,
        ),
    ];
    if (node['menu'] is List) {
      trailing.add(
        _RenderNode(
          node: {'type': 'Menu', 'items': node['menu']},
          state: state,
          onAction: onAction,
          ephemeral: ephemeral,
          path: '$path#menu',
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
      child: Row(
        children: [
          if (leading is Map) ...[
            iconBtn(
              leading['icon']?.toString() ?? 'arrow_back',
              leading['action_id']?.toString(),
              _resolvePayload(leading['action_payload']),
              spec: leading,
            ),
            SizedBox(width: tok.space('tight')),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title.isNotEmpty)
                  Text(
                    title,
                    style: tok.headingStyle('h3'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: tok.bodyStyle('sm', color: tok.textMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          ...trailing,
        ],
      ),
    );
  }

  // PageHeader: the standardized page HERO in one node — overline + heading +
  // supporting text + a trailing row of FULL buttons (not the icon-only affordances
  // Toolbar carries). Replaces the hand-laid Band -> Overline+Heading+Text+buttons
  // stack that opens ~20 screens, so headers stay uniform and single-node.
  //   {"type":"PageHeader","overline":"Season 3","title":"Standings",
  //    "subtitle":"Updated after every match",
  //    "actions":[{"label":"New match","action_id":"add_match","variant":"primary"}]}
  Widget _pageHeader(BuildContext context) {
    final tok = t(context);
    final overline = StateResolver.resolveString(
      node['overline'] ?? node['eyebrow'],
      state,
    );
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(
      node['subtitle'] ?? node['text'] ?? node['description'],
      state,
    );
    final actions = StateResolver.resolveList(
      node['actions'],
      state,
    ).whereType<Map>().toList();
    // BACK. Historically rendered as a ONE-ITEM Breadcrumbs, and _breadcrumbs
    // refuses to attach a tap handler to the last crumb — so the declared back
    // control painted as inert bold text and its action never fired. On a build
    // with no top-level `nav`, on a screen that isn't present:"sheet", that was
    // the only exit: the user was stranded.
    //
    // Now it is a real control, and the platform guarantees an exit rather than
    // relying on the generator to author one: an authored action_id still wins,
    // otherwise (or when `back` is absent entirely and there is a screen trail
    // to unwind) it emits __back__ and the host pops $local.__screen_stack__.
    final back = node['back'];
    final canPop = StateResolver.resolveList(
      r'$local.__screen_stack__',
      state,
    ).isNotEmpty;

    String? backLabel;
    String? backAction;
    if (back is Map) {
      final l = StateResolver.resolveString(back['label'], state);
      backLabel = l.isEmpty ? 'Back' : l;
      final a = back['action_id'];
      if (a is String && a.isNotEmpty) backAction = a;
    } else if (back is String && back.trim().isNotEmpty) {
      backLabel = back;
    } else if (back == true || (back == null && canPop)) {
      backLabel = 'Back';
    }
    // Nothing authored to run and nothing to unwind — draw no control at all
    // rather than another dead one.
    if (backAction == null && !canPop) backLabel = null;
    // Collapsed to a plain non-nullable String so the widget below needs no
    // null-promotion of a locally-reassigned variable.
    final String backText = backLabel ?? '';


    // Actions render as REAL Buttons (via _child) so tone/variant/confirm and
    // role gating all work exactly like a standalone Button.
    final actionWidgets = <Widget>[
      for (var i = 0; i < actions.length; i++)
        _child(context, {
          'type': 'Button',
          if (actions[i]['label'] != null) 'label': actions[i]['label'],
          if (actions[i]['icon'] != null) 'icon': actions[i]['icon'],
          if (actions[i]['action_id'] != null)
            'action_id': actions[i]['action_id'],
          if (actions[i]['action_payload'] != null)
            'action_payload': actions[i]['action_payload'],
          // Forward the zero-plumbing modal triggers so a header action can
          // open/close a Modal on the same screen exactly like a standalone
          // Button (honored via _applyModalTriggers). A header action whose
          // ONLY behavior is "opens_modal" (e.g. "Add tenant", "New poll") was
          // otherwise materialized as a Button with no action_id and no modal
          // trigger — a dead button.
          if (actions[i]['opens_modal'] != null)
            'opens_modal': actions[i]['opens_modal'],
          if (actions[i]['closes_modal'] != null)
            'closes_modal': actions[i]['closes_modal'],
          'variant': actions[i]['variant'] ?? actions[i]['tone'] ?? 'secondary',
          if (actions[i]['confirm'] != null) 'confirm': actions[i]['confirm'],
          if (actions[i]['visible_roles'] != null)
            'visible_roles': actions[i]['visible_roles'],
          if (actions[i]['visible_when'] != null)
            'visible_when': actions[i]['visible_when'],
        }, i),
    ];

    final headingBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (backText.isNotEmpty) ...[
          // One name, said once: "Back", or "Back to Lots" – never "Back to
          // Back Back" (the walk's screen-reader note), so the visible words
          // stay out of the tree.
          Semantics(
            button: true,
            label: backText.toLowerCase() == 'back' ? 'Back' : 'Back to $backText',
            excludeSemantics: true,
            onTap: () => onAction?.call(backAction ?? '__back__', const {}),
            child: InkWell(
              borderRadius: tok.brFor('control'),
              onTap: () => onAction?.call(backAction ?? '__back__', const {}),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: tok.space('xtight'),
                  horizontal: tok.space('xtight'),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_left, size: 18, color: tok.accentInk),
                    SizedBox(width: tok.space('xtight')),
                    Text(
                      backText,
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'medium',
                        color: tok.accentInk,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(height: tok.space('tight')),
        ],
        // All three text slots go through _maybeEditableText so the owner can
        // tap-to-edit them in Edit Mode exactly like a standalone Heading/Text
        // (hoist_content stamps them into $state._cN keys server-side; a plain
        // Text here left the page's own title the ONE thing you couldn't edit).
        if (overline.isNotEmpty) ...[
          _maybeEditableText(
            context,
            display: overline.toUpperCase(),
            style: tok.headingStyle('overline', color: tok.accentInk),
            expr: node['overline'] ?? node['eyebrow'],
            slot: 'overline',
          ),
          SizedBox(height: tok.space('xtight')),
        ],
        if (title.isNotEmpty)
          _maybeEditableText(
            context,
            display: title,
            style: tok.headingStyle('h1', color: tok.textStrong),
            expr: node['title'],
            slot: 'title',
          ),
        if (subtitle.isNotEmpty) ...[
          SizedBox(height: tok.space('xtight')),
          _maybeEditableText(
            context,
            display: subtitle,
            style: tok.bodyStyle('md', color: tok.textMuted),
            multiline: true,
            expr: node['subtitle'] ?? node['text'] ?? node['description'],
            slot: 'subtitle',
          ),
        ],
      ],
    );

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          // Wide: heading left, actions right on one row. Narrow: actions wrap
          // beneath the heading.
          final narrow = constraints.maxWidth < 560;
          if (narrow || actionWidgets.isEmpty) {
            // Full width, always: without it a header with no actions
            // shrink-wraps, and the page's capCenter (Align.topCenter) then
            // CENTERS the whole heading block on wide screens. A page header
            // is left-anchored chrome — it must claim the row.
            return SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  headingBlock,
                  if (actionWidgets.isNotEmpty) ...[
                    SizedBox(height: tok.space('snug')),
                    Wrap(
                      spacing: tok.space('tight'),
                      runSpacing: tok.space('tight'),
                      children: actionWidgets,
                    ),
                  ],
                ],
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: headingBlock),
              SizedBox(width: tok.space('normal')),
              Wrap(
                spacing: tok.space('tight'),
                runSpacing: tok.space('tight'),
                children: actionWidgets,
              ),
            ],
          );
        },
      ),
    );
  }

  // AsyncContent: the skeleton → content → empty tri-state around ONE async
  // target (an llm_prompt / fetch_data / ai_extract result), so authors stop
  // hand-wiring a parallel "<x>_pending" flag + a Skeleton + an EmptyState + a
  // visible_when for every generated field. Reuses the SAME auto-pending signal
  // the data lists already read (_pendingSource): while pending → shimmer; when
  // landed-but-empty → the declared "empty"; when filled → the children.
  //   {"type":"AsyncContent","source":"$state.summary","empty":{...},
  //    "children":[{"type":"Markdown","content":"$state.summary"}]}
  Widget _asyncContent(BuildContext context) {
    final tok = t(context);
    final source = node['source'] ?? node['data_source'];

    if (_pendingSource(context, source)) {
      return _skeletonRows(
        tok,
        rows: (node['skeleton_rows'] is num)
            ? (node['skeleton_rows'] as num).toInt()
            : 3,
      );
    }

    final val = StateResolver.resolve(source, state);
    final isEmpty = val == null ||
        (val is String && val.trim().isEmpty) ||
        (val is List && val.isEmpty) ||
        (val is Map && val.isEmpty);
    if (isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    final kids = StateResolver.resolveList(node['children'], state)
        .whereType<Map>()
        .toList();
    if (kids.isEmpty) {
      final tmpl = node['template'];
      if (tmpl is Map) {
        return _child(context, tmpl, 0, slotKey: 'template',
          slotJsonPath: jsonPath == null ? null : [...jsonPath!, 'template'], slotSiblings: 1);
      }
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < kids.length; i++)
          _child(context, Map<String, dynamic>.from(kids[i]), i),
      ],
    );
  }

  // CheckRow: the "mark done / ✓ done — undo" row as ONE node. A tappable row
  // with a checkbox reflecting a bound bool; tapping fires action_id when
  // unchecked and reverse_action_id when checked (both with the row payload),
  // collapsing the two mutually-exclusive Buttons templates hand-write per list
  // row. checked reads $state/$local/$item; title/subtitle are plain text.
  //   {"type":"CheckRow","checked":"$ch.done","action_id":"complete",
  //    "reverse_action_id":"reopen","action_payload":"$ch","title":"$ch.name"}
  Widget _checkRow(BuildContext context) {
    final tok = t(context);
    final checked = StateResolver.resolveBool(node['checked'], state);
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    // Trailing text/badge on the right (e.g. "$ch.points pts") — so a CheckRow
    // can absorb a done-row that carried a metric without regressing to a bare
    // title. Matches ListRow's `trailing`.
    final trailing = StateResolver.resolveString(node['trailing'], state);
    final actionId = node['action_id'] as String?;
    final reverseId =
        (node['reverse_action_id'] ?? node['undo_action_id']) as String?;
    final payload = _resolvePayload(node['action_payload']);

    void onTap() {
      final id = checked ? reverseId : actionId;
      if (id != null && id.isNotEmpty) onAction?.call(id, payload);
    }

    // If checked has no reverse action, a done row is inert (not tappable) —
    // avoids a dead tap that looks live.
    final tappable =
        (checked && (reverseId != null && reverseId.isNotEmpty)) ||
        (!checked && (actionId != null && actionId.isNotEmpty));

    return InkWell(
      borderRadius: tok.brFor('control'),
      onTap: tappable ? onTap : null,
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: tok.space('tight'),
          horizontal: tok.space('tight'),
        ),
        child: Row(
          children: [
            Icon(
              checked ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 22,
              color: checked ? tok.toneInk('success') : tok.textMuted,
            ),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (title.isNotEmpty)
                    Text(
                      title,
                      style: roleStyle(TextRole.rowTitle, tokens: tok).copyWith(
                        decoration:
                            checked ? TextDecoration.lineThrough : null,
                        color: checked ? tok.textMuted : tok.textStrong,
                      ),
                    ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      style: roleStyle(TextRole.rowLine, tokens: tok),
                    ),
                ],
              ),
            ),
            if (trailing.isNotEmpty) ...[
              SizedBox(width: tok.space('snug')),
              Text(
                trailing,
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // SPLIT VIEW — responsive master / detail. On WIDE (web/tablet) it's a side-
  // by-side pane (list left, detail right); on NARROW (phone) it shows the
  // master, and — when a "bind" ($local selection key) is set — swaps to the
  // detail with a Back affordance that clears the bind. The enterprise list-and-
  // detail layout that "just works" on every screen. {master:<node>,
  // detail:<node>, bind?:"$local.selected_id", master_width?}.
  // ==========================================================================
  Widget _splitView(BuildContext context) {
    final tok = t(context);
    final master = node['master'];
    final detail = node['detail'];
    if (master is! Map && detail is! Map) return const SizedBox.shrink();
    final wide = isWide(context);
    final masterWidth = _optDouble(node['master_width']) ?? 320;
    final bind = node['bind'] as String? ?? '';
    final selected = bind.isNotEmpty
        ? StateResolver.resolveBindString(bind, state)
        : '';

    final id = '${node['nid'] ?? path}';
    final editing = EditScope.of(context);
    final preview = editing ? ephemeral.get<Map>(_inspectionKey, const {})[id] : null;
    Widget? pane(String name, dynamic child, int index) {
      if (child is! Map) return null;
      final body = _child(
        context,
        child,
        index,
        slotKey: name,
        readOnlyPreview: !wide && preview != null,
        slotJsonPath: jsonPath == null ? null : [...jsonPath!, name],
        slotSiblings: 1,
      );
      return editing && !wide ? _EditInspection(id: id, labels: _inspectionLabels(node), child: body) : body;
    }
    final masterW = pane('master', master, 0);
    final detailW = pane('detail', detail, 1);

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: masterWidth,
            child: masterW ?? const SizedBox.shrink(),
          ),
          SizedBox(width: tok.space('normal')),
          Expanded(child: detailW ?? const SizedBox.shrink()),
        ],
      );
    }

    // Narrow: master by default; a selection swaps in the detail + a Back row.
    if (preview == 'detail' && detailW != null) return detailW;
    if (preview == 'master' && masterW != null) return masterW;
    if (bind.isNotEmpty && selected.isNotEmpty && detailW != null) {
      final normalized = StateResolver.normalizeBind(bind);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#back',
            onTap: () => onAction?.call('__input_update__', {
              'bind': normalized,
              'value': '',
            }),
            builder: (_, __) => Padding(
              padding: EdgeInsets.only(bottom: tok.space('tight')),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.chevron_left,
                    size: 20,
                    color: tok.toneInk('accent'),
                  ),
                  Text(
                    'Back',
                    style: tok.bodyStyle(
                      'sm',
                      weight: 'semibold',
                      color: tok.toneInk('accent'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          detailW,
        ],
      );
    }
    return masterW ?? const SizedBox.shrink();
  }

  // ==========================================================================
  // ATTACHMENT LIST — a list of uploaded files (type icon + name + size), each
  // tappable to open (fires action_id — wire an open_url with $item.url) with an
  // optional remove (× → remove_action). The companion to FileInput for tickets,
  // records, expenses, messages. data_source:[{name,url?,size?,type?/ext?}].
  // ==========================================================================
  Widget _attachmentList(BuildContext context) {
    final tok = t(context);
    final rows = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (rows.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final actionId = node['action_id'] as String?;
    final removeAction = node['remove_action'] as String?;

    IconData iconFor(String name, String type) {
      final s = (type.isNotEmpty ? type : name).toLowerCase();
      if (s.contains('pdf')) return Icons.picture_as_pdf;
      if (RegExp(r'(png|jpe?g|gif|webp|heic|svg|image)').hasMatch(s)) {
        return Icons.image;
      }
      if (RegExp(r'(mp4|mov|webm|avi|video)').hasMatch(s)) return Icons.movie;
      if (RegExp(r'(mp3|wav|m4a|aac|audio)').hasMatch(s))
        return Icons.audiotrack;
      if (RegExp(r'(xls|xlsx|csv|sheet)').hasMatch(s)) return Icons.table_chart;
      if (RegExp(r'(doc|docx|txt|md)').hasMatch(s)) return Icons.description;
      if (RegExp(r'(zip|rar|7z)').hasMatch(s)) return Icons.folder_zip;
      return Icons.insert_drive_file;
    }

    Widget rowW(Map r) {
      final name = StateResolver.resolveString(r['name'] ?? r['title'], state);
      final size = StateResolver.resolveString(r['size'], state);
      final type = StateResolver.resolveString(r['type'] ?? r['ext'], state);
      final tile = Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('tight'),
        ),
        margin: EdgeInsets.only(bottom: tok.space('tight')),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tok.toneSoft('accent'),
                borderRadius: tok.brFor('control'),
              ),
              child: Icon(
                iconFor(name, type),
                size: 20,
                color: tok.toneInk('accent'),
              ),
            ),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    style: tok.bodyStyle('md', weight: 'semibold'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (size.isNotEmpty)
                    Text(
                      size,
                      style: tok.bodyStyle('xs', color: tok.textMuted),
                    ),
                ],
              ),
            ),
            if (removeAction != null && removeAction.isNotEmpty)
              IconButton(
                icon: Icon(Icons.close, size: 18, color: tok.textFaint),
                onPressed: () =>
                    onAction?.call(removeAction, Map<String, dynamic>.from(r)),
              )
            else if (actionId != null && actionId.isNotEmpty)
              Icon(Icons.download, size: 18, color: tok.textMuted),
          ],
        ),
      );
      if (actionId == null || actionId.isEmpty) return tile;
      return _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#att${name.hashCode}',
        onTap: () => onAction?.call(actionId, Map<String, dynamic>.from(r)),
        builder: (_, __) => tile,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [for (final r in rows) rowW(r)],
    );
  }

  // ==========================================================================
  // WIZARD — a gated multi-step flow. children are the steps; a progress bar +
  // Back/Next walk them (index is ephemeral); the final Next fires action_id.
  // Optional "steps" gives per-step titles.
  // ==========================================================================
  Widget _wizard(BuildContext context) {
    final tok = t(context);
    final steps = (node['children'] as List?)?.whereType<Map>().toList() ?? [];
    if (steps.isEmpty) return const SizedBox.shrink();
    final labels = StateResolver.resolveList(node['steps'], state);
    final actionId = node['action_id'] as String?;
    final idxKey = '$path#wiz';
    var idx = ephemeral.get<int>(idxKey, 0);
    if (idx < 0) idx = 0;
    if (idx >= steps.length) idx = steps.length - 1;

    final bars = <Widget>[];
    for (var i = 0; i < steps.length; i++) {
      bars.add(
        Expanded(
          child: Container(
            height: 4,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: i <= idx ? tok.accent : tok.surfaceInset,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      );
    }
    final stepLabel = idx < labels.length
        ? '${labels[idx]}'
        : 'Step ${idx + 1} of ${steps.length}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: bars),
        SizedBox(height: tok.space('xtight')),
        Text(
          stepLabel,
          style: tok.bodyStyle('sm', weight: 'semibold', color: tok.textMuted),
        ),
        SizedBox(height: tok.space('normal')),
        _child(context, steps[idx], idx),
        SizedBox(height: tok.space('normal')),
        Row(
          children: [
            if (idx > 0)
              OutlinedButton(
                onPressed: () => ephemeral.set(idxKey, idx - 1),
                child: const Text('Back'),
              ),
            const Spacer(),
            FilledButton(
              onPressed: () {
                if (idx < steps.length - 1) {
                  ephemeral.set(idxKey, idx + 1);
                } else if (actionId != null) {
                  onAction?.call(actionId, null);
                }
              },
              style: FilledButton.styleFrom(backgroundColor: tok.accent),
              child: Text(idx < steps.length - 1 ? 'Next' : 'Finish'),
            ),
          ],
        ),
      ],
    );
  }

  // ==========================================================================
  // SLOTPICKER — pick an available time slot. data_source is a list of
  // {id, label, available}; tap writes the id to "bind" and/or fires action_id.
  // Unavailable slots are disabled + struck through.
  // ==========================================================================
  Widget _slotPicker(BuildContext context) {
    final tok = t(context);

    // GENERATED MODE — the slots come from a business-hours SPEC, not baked
    // records. The grid is built from the device clock every render (never
    // stale), past times are excluded, and slots already claimed (rows in
    // booked_source whose booked_key matches) render struck-through. Slot ids
    // are deterministic wall-clock stamps ("2026-07-14T14:00") — the same on
    // every device — so they plug straight into unique_by claims. Tap payload
    // is {id, label} so bookings can store both the claim key and the
    // human-readable time.
    final generate = node['generate'];
    if (generate is Map) return _generatedSlotPicker(context, tok, generate);

    final slots = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (slots.isEmpty) return const SizedBox.shrink();
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalized = bind != null ? StateResolver.normalizeBind(bind) : null;
    final selected = bind != null
        ? StateResolver.resolveBindString(bind, state)
        : '';
    final chips = <Widget>[];
    for (final s in slots) {
      final id = _firstField(s, ['id', 'value']);
      final label = _firstField(s, ['label', 'time', 'slot', 'name']);
      final av = s['available'];
      final avail = av == null || av == true || av == 'true';
      final isSel = normalized != null && selected == id && id.isNotEmpty;
      chips.add(
        GestureDetector(
          onTap: !avail
              ? null
              : () {
                  if (normalized != null) {
                    onAction?.call('__input_update__', {
                      'bind': normalized,
                      'value': id,
                    });
                  }
                  // CONTRACT: SlotPicker's action payload is {id, label} in
                  // BOTH modes (the generated-hours path already sent it).
                  // Records mode used to send the bare id, so an action
                  // reading $action_payload.id — the spelling the catalog's
                  // payload contract teaches and the validator blesses —
                  // resolved to nothing.
                  if (actionId != null) {
                    onAction?.call(actionId, {'id': id, 'label': label});
                  }
                },
          child: Container(
            padding: tok.padSymmetric(h: 'snug', v: 'tight'),
            decoration: BoxDecoration(
              color: !avail
                  ? tok.surfaceInset
                  : (isSel ? tok.accent : tok.surface),
              borderRadius: tok.brFor('control'),
              border: Border.all(color: isSel ? tok.accent : tok.border),
            ),
            child: Text(
              label,
              style: tok
                  .bodyStyle(
                    'sm',
                    weight: 'semibold',
                    color: !avail
                        ? tok.textFaint
                        : (isSel ? tok.onAccent : tok.text),
                  )
                  .copyWith(
                    decoration: !avail ? TextDecoration.lineThrough : null,
                  ),
            ),
          ),
        ),
      );
    }
    return Wrap(
      spacing: tok.space('tight'),
      runSpacing: tok.space('tight'),
      children: chips,
    );
  }

  // Slots from a business-hours spec: days (weekday names), open/close
  // ("HH:MM"), duration_minutes, horizon_days. Grouped by day for scanability.
  Widget _generatedSlotPicker(
    BuildContext context,
    DesignTokens tok,
    Map spec,
  ) {
    // Which ids are already claimed?
    final bookedKey = (node['booked_key'] as String?) ?? 'slot_id';
    final booked = <String>{};
    for (final row in StateResolver.resolveList(node['booked_source'], state)) {
      if (row is Map) {
        final v = row[bookedKey];
        if (v != null) booked.add('$v');
      } else if (row is String) {
        booked.add(row);
      }
    }

    final byDay = _generateSlots(spec, booked);
    if (byDay.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalized = bind != null ? StateResolver.normalizeBind(bind) : null;
    final selected = bind != null
        ? StateResolver.resolveBindString(bind, state)
        : '';

    final sections = <Widget>[];
    byDay.forEach((header, slots) {
      sections.add(
        Padding(
          padding: EdgeInsets.only(
            top: sections.isEmpty ? 0 : tok.space('snug'),
            bottom: tok.space('xtight'),
          ),
          child: Text(
            header,
            style: tok.bodyStyle('sm', weight: 'bold', color: tok.textMuted),
          ),
        ),
      );
      sections.add(
        Wrap(
          spacing: tok.space('tight'),
          runSpacing: tok.space('tight'),
          children: [
            for (final s in slots)
              _slotChip(
                tok,
                id: s['id'] as String,
                label: s['label'] as String,
                available: s['available'] as bool,
                isSelected:
                    normalized != null &&
                    selected == s['id'] &&
                    (s['id'] as String).isNotEmpty,
                onTap: () {
                  if (normalized != null) {
                    onAction?.call('__input_update__', {
                      'bind': normalized,
                      'value': s['id'],
                    });
                  }
                  if (actionId != null) {
                    onAction?.call(actionId, {
                      'id': s['id'],
                      'label': '$header, ${s['label']}',
                    });
                  }
                },
              ),
          ],
        ),
      );
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: sections,
    );
  }

  Widget _slotChip(
    DesignTokens tok, {
    required String id,
    required String label,
    required bool available,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: available ? onTap : null,
      child: Container(
        padding: tok.padSymmetric(h: 'snug', v: 'tight'),
        decoration: BoxDecoration(
          color: !available
              ? tok.surfaceInset
              : (isSelected ? tok.accent : tok.surface),
          borderRadius: tok.brFor('control'),
          border: Border.all(color: isSelected ? tok.accent : tok.border),
        ),
        child: Text(
          label,
          style: tok
              .bodyStyle(
                'sm',
                weight: 'semibold',
                color: !available
                    ? tok.textFaint
                    : (isSelected ? tok.onAccent : tok.text),
              )
              .copyWith(
                decoration: !available ? TextDecoration.lineThrough : null,
              ),
        ),
      ),
    );
  }

  /// day-header -> ordered slot maps {id, label, available}. Pure clock math;
  /// wall-clock ids ("2026-07-14T14:00") are the deterministic claim keys.
  Map<String, List<Map<String, dynamic>>> _generateSlots(
    Map spec,
    Set<String> booked,
  ) {
    const dayNames = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

    Set<String> parseDays(dynamic v) {
      if (v is! List || v.isEmpty) return dayNames.toSet();
      final out = <String>{};
      for (final d in v) {
        final s = '$d'.toLowerCase();
        if (s.length >= 3) out.add(s.substring(0, 3));
      }
      return out.isEmpty ? dayNames.toSet() : out;
    }

    int parseHm(dynamic v, int fallback) {
      if (v is! String) return fallback;
      final parts = v.split(':');
      final h = int.tryParse(parts[0]);
      final m = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
      if (h == null || h < 0 || h > 24) return fallback;
      return h * 60 + m.clamp(0, 59);
    }

    final days = parseDays(spec['days']);
    final open = parseHm(spec['open'], 9 * 60);
    final close = parseHm(spec['close'], 17 * 60);
    final rawDur = spec['duration_minutes'];
    final duration = (rawDur is num ? rawDur.toInt() : 30)
        .clamp(5, 24 * 60)
        .toInt();
    final rawHorizon = spec['horizon_days'];
    final horizon = (rawHorizon is num ? rawHorizon.toInt() : 14)
        .clamp(1, 30)
        .toInt();

    final now = DateTime.now();
    final headerFmt = DateFormat('EEE, MMM d');
    final timeFmt = DateFormat.jm();
    final out = <String, List<Map<String, dynamic>>>{};

    for (var d = 0; d < horizon; d++) {
      final day = DateTime(now.year, now.month, now.day + d);
      if (!days.contains(dayNames[day.weekday - 1])) continue;
      final slots = <Map<String, dynamic>>[];
      for (var m = open; m + duration <= close; m += duration) {
        final start = DateTime(day.year, day.month, day.day, m ~/ 60, m % 60);
        if (!start.isAfter(now)) continue; // never offer the past
        final id =
            '${start.year.toString().padLeft(4, '0')}-'
            '${start.month.toString().padLeft(2, '0')}-'
            '${start.day.toString().padLeft(2, '0')}T'
            '${start.hour.toString().padLeft(2, '0')}:'
            '${start.minute.toString().padLeft(2, '0')}';
        slots.add({
          'id': id,
          'label': timeFmt.format(start),
          'available': !booked.contains(id),
        });
      }
      if (slots.isNotEmpty) out[headerFmt.format(day)] = slots;
    }
    return out;
  }
}
