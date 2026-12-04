part of '../ast_renderer.dart';

// Status toggle, category field, slot board, availability, bracket, callout, steps, sidebar, nav bar, drawer, tooltip, icons.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _BookingNavBuilders on _RenderNode {

  // ==========================================================================
  // StatusToggle: compact per-row status control. Tapping a segment fires
  // action_id with {id: <resolved action_payload>, value: <segment value>}
  // (or, when action_payload is a map, that map merged with {value: ...}). One
  // node replaces the row of 2-3 "set status" buttons (out/low/stocked,
  // todo/done). options: [{value,label?,tone?}] or bare scalars.
  // ==========================================================================
  Widget _statusToggle(BuildContext context) {
    final tok = t(context);
    final current = StateResolver.resolveString(node['value'], state);
    final actionId = node['action_id'] as String?;
    final base = _resolvePayload(node['action_payload']);
    final raw = node['options'];
    final options = <Map>[];
    if (raw is List) {
      for (final o in raw) {
        options.add(o is Map ? o : {'value': '$o', 'label': '$o'});
      }
    }
    dynamic payloadFor(String val) =>
        base is Map ? {...base, 'value': val} : {'id': base, 'value': val};
    final fallbackTone = _resolveTone(node, fallback: 'accent');

    Widget seg(Map o, {required bool fill}) {
      final val = (o['value'] ?? '').toString();
      final selected = val == current;
      final tone = (o['tone'] as String?) ?? fallbackTone;
      return GestureDetector(
        onTap: actionId == null
            ? null
            : () => onAction?.call(actionId, payloadFor(val)),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: EdgeInsets.symmetric(
            horizontal: fill ? tok.space('tight') : tok.space('normal'),
            vertical: tok.space('tight'),
          ),
          decoration: BoxDecoration(
            color: selected ? tok.toneColor(tone) : Colors.transparent,
            borderRadius: tok.brFor('control'),
          ),
          child: Text(
            StateResolver.resolveString(o['label'] ?? o['value'], state),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tok.bodyStyle(
              'sm',
              weight: selected ? 'semibold' : 'normal',
              color: selected ? tok.onTone(tone) : tok.textMuted,
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final bounded = constraints.maxWidth.isFinite;
        return _finiteWidth(
          context,
          Container(
            padding: EdgeInsets.all(tok.space('xtight')),
            decoration: BoxDecoration(
              color: tok.surfaceInset,
              borderRadius: tok.brFor('control'),
            ),
            child: Row(
              mainAxisSize: bounded ? MainAxisSize.max : MainAxisSize.min,
              children: [
                for (final o in options)
                  bounded
                      ? Expanded(child: seg(o, fill: true))
                      : seg(o, fill: false),
              ],
            ),
          ),
        );
      },
    );
  }

  // StatusButton: a status MACHINE in one node. Declare the states once (each
  // {value, label, tone, next?}); it renders the CURRENT state as a toned badge
  // and, on tap, fires action_id with the NEXT state's value (payload merges the
  // row + {value:<next>}). Terminal states (no "next", or last in order) render a
  // static badge. This kills the dangerous dual write (status:"ready" AND a
  // parallel ready:true bool) — there is ONE status field, and per-status counts
  // come from inline StatRow/StatCard "where":{"status":"..."}.
  //   {"type":"StatusButton","value":"$o.status","action_id":"advance","action_payload":"$o",
  //    "states":[{"value":"new","label":"New","tone":"info","next":"cooking"},
  //              {"value":"cooking","label":"Cooking","tone":"warning","next":"ready"},
  //              {"value":"ready","label":"Ready","tone":"success"}]}
  Widget _statusButton(BuildContext context) {
    final tok = t(context);
    final current = StateResolver.resolveString(node['value'], state);
    final actionId = node['action_id'] as String?;
    final base = _resolvePayload(node['action_payload']);

    final states = <Map>[];
    final raw = node['states'] ?? node['options'];
    if (raw is List) {
      for (final s in raw) {
        states.add(s is Map ? s : {'value': '$s', 'label': '$s'});
      }
    }
    if (states.isEmpty) return const SizedBox.shrink();

    // Locate the current state (fall back to the first, so a blank/unknown value
    // still renders and can advance into the machine).
    var idx = states.indexWhere((s) => '${s['value'] ?? ''}' == current);
    if (idx < 0) idx = 0;
    final def = states[idx];
    final tone = (def['tone'] as String?) ?? 'neutral';
    final label = StateResolver.resolveString(
      def['label'] ?? def['value'],
      state,
    );

    // Next state: an explicit "next" value wins; else the following state in
    // declared order; else this is terminal.
    String? nextVal;
    final explicitNext = def['next'];
    if (explicitNext != null && '$explicitNext'.isNotEmpty) {
      nextVal = '$explicitNext';
    } else if (idx + 1 < states.length) {
      nextVal = '${states[idx + 1]['value'] ?? ''}';
    }

    dynamic payloadFor(String val) =>
        base is Map ? {...base, 'value': val} : {'id': base, 'value': val};

    final canAdvance =
        actionId != null && nextVal != null && nextVal.isNotEmpty;

    final badge = Container(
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
          Text(
            label,
            style: tok.bodyStyle('sm', weight: 'semibold', color: tok.toneText(tone)),
          ),
          if (canAdvance) ...[
            SizedBox(width: tok.space('xtight')),
            Icon(Icons.arrow_forward, size: 13, color: tok.toneText(tone)),
          ],
        ],
      ),
    );

    if (!canAdvance) return badge;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#statusbtn',
      onTap: () => onAction?.call(actionId, payloadFor(nextVal!)),
      builder: (_, __) => badge,
    );
  }

  // ==========================================================================
  // CategoryField: an editable, owner-curated set of options that ALSO feeds a
  // picker. Renders a Select bound to `bind` (options come from the same
  // `items` array) plus the editable ChipGroup for `items`. One node instead of
  // the array + ChipGroup + Select(options_source) trio wired by hand. The chip
  // set is editable by the owner in Edit Mode (ChipGroup's own behavior).
  // ==========================================================================
  Widget _categoryField(BuildContext context) {
    final tok = t(context);
    final items = node['items'];
    final bind = node['bind'];
    final children = <Widget>[];
    if (bind != null) {
      children.add(
        _child(context, {
          'type': 'Select',
          'bind': bind,
          'label': node['label'],
          'options_source': items,
        }, 0),
      );
      children.add(SizedBox(height: tok.space('snug')));
    }
    children.add(
      _child(context, {
        'type': 'ChipGroup',
        'items': items,
        'placeholder': node['placeholder'],
        'tone': node['tone'] ?? 'accent',
      }, 1),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  // ==========================================================================
  // SlotBoard: the booking/appointment machinery in one node. Bound to a slots
  // array (each {id, label, available, ...booking fields}) it renders role-aware:
  //   • a PARTICIPANT sees only OPEN slots, each with a "Book" button that fires
  //     book_action with {id} (the app captures name/contact in inputs ABOVE the
  //     board; book_action reads those $local keys + $action_payload.id). Gate
  //     booking on those inputs with "requires".
  //   • the OWNER sees ALL slots — booked ones show their booking fields + a
  //     "Free up" (free_action), open ones a "Delete" (delete_action) — plus an
  //     inline add-opening row (add_action + add_bind).
  //   • a participant ALSO sees the slots they booked themselves (the row's
  //     who_key is their $context.caller_id), "Booked for you", with "Cancel
  //     booking" when the board declares a release_action. MANUAL-LIFECYCLE-
  //     AUDIT F30: a booking vanished from the booker's own board ("No open
  //     times right now"), so they could neither check the time nor give
  //     back that one slot. Nobody else's booking is shown.
  // Replaces the SlotPicker + book button + hand-built owner slot list that every
  // booking app repeats.
  // ==========================================================================
  /// A slot's row title: its label, else its time (MANUAL-LIFECYCLE-AUDIT
  /// F38). The host's Add takes a row with only When filled, and the board
  /// drew it as a bare "Open" – a guest could book a time they couldn't see.
  static String _slotTitle(Map s, String labelKey, String? atKey) {
    final label = '${s[labelKey] ?? ''}'.trim();
    if (label.isNotEmpty || atKey == null || atKey.isEmpty) return label;
    final at = s[atKey];
    if (at == null || '$at'.trim().isEmpty) return label;
    return [Formatters.apply(at, 'date:weekday_date'), Formatters.apply(at, 'date:time')]
        .where((p) => p.isNotEmpty)
        .join(' · ');
  }

  Widget _slotBoard(BuildContext context) {
    final tok = t(context);
    final slots = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    // "mode":"book"|"manage" forces a view; otherwise auto by is_owner (handy for
    // a single-screen app where the owner and visitors share one board).
    final mode = node['mode'] as String?;
    final ownerView = mode != null
        ? mode == 'manage'
        : _hostViewer(state);
    final labelKey = (node['label_key'] ?? 'label').toString();
    final availKey = (node['available_key'] ?? 'available').toString();
    final bookAction = node['book_action'] as String?;
    final freeAction = node['free_action'] as String?;
    final deleteAction = node['delete_action'] as String?;
    final bookedAction = node['booked_action'] as String?;
    final releaseAction = node['release_action'] as String?;
    final bookedLabel = (node['booked_action_label'] ?? 'Remind').toString();
    final addAction = node['add_action'] as String?;
    final addBind = node['add_bind'];
    final requires = node['requires'];
    final bookedFields =
        (node['booked_fields'] as List?)?.map((e) => e.toString()).toList() ??
        const <String>[];

    bool avail(Map s) => s[availKey] == true || s[availKey] == 'true';

    // The viewer's own bookings, by identity (never by name).
    final whoKey = node['who_key']?.toString();
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    bool mine(Map s) =>
        whoKey != null && whoKey.isNotEmpty && callerId.isNotEmpty && !avail(s) && '${s[whoKey] ?? ''}' == callerId;

    final children = <Widget>[];

    // Owner: inline add-opening row.
    if (ownerView && addAction != null && addBind != null) {
      children.add(
        _child(context, {
          'type': 'Flex',
          'direction': 'row',
          'gap': 'snug',
          'align': 'end',
          'stack_mobile': true,
          'children': [
            {
              'type': 'TextInput',
              'bind': addBind,
              'label': 'New opening',
              'placeholder': 'e.g. Thu 3:00 PM',
              'expanded': true,
            },
            {
              'type': 'Button',
              'label': 'Add',
              'icon': 'plus',
              'action_id': addAction,
              'variant': 'secondary',
              'disabled_when_empty': addBind,
            },
          ],
        }, 0),
      );
      children.add(SizedBox(height: tok.space('snug')));
    }

    // A participant's own bookings lead, then the open times.
    final visible = ownerView ? slots : [...slots.where(mine), ...slots.where(avail)];

    // F31: the host's per-person limit. At it, the open times stay in view
    // but lose Book, and the board says why – the server refuses the take
    // anyway (`ActionExecutor.board_limit_reached/6`).
    final perPerson = node['per_person'] is int ? node['per_person'] as int : null;
    final atLimit = !ownerView && perPerson != null && perPerson > 0 && slots.where(mine).length >= perPerson;
    // GOING ONLY (the host's option, Oct 10 2026): someone whose answer is
    // not Going sees the open times without Book, and why. The server
    // refuses the take anyway.
    final rsvpMine = (state[r'$rsvp'] is Map ? (state[r'$rsvp'] as Map)['mine'] : null);
    final notGoing = !ownerView && node['going_only'] == true && !(rsvpMine is Map && rsvpMine['status'] == 'going');
    if (notGoing && slots.any(avail)) {
      children.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('tight')),
          child: Text('Booking is for people who are going – answer Going first.', style: tok.bodyStyle('sm', color: tok.textMuted)),
        ),
      );
    } else if (atLimit && slots.any(avail)) {
      children.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('tight')),
          child: Text(
            perPerson == 1
                ? 'One each – cancel yours to pick another.'
                : '$perPerson each – cancel one of yours to pick another.',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ),
      );
    }

    // Author escape hatch: arbitrary extra actions per slot state (a normal
    // ListRow action spec each). The whole slot record is injected as the
    // payload unless the spec already carries its own action_payload — so the
    // component never blocks an ask it didn't anticipate.
    final openActions =
        (node['open_actions'] as List?)?.whereType<Map>().toList() ?? const [];
    final bookedActions =
        (node['booked_actions'] as List?)?.whereType<Map>().toList() ??
        const [];
    final slotIcon = (node['slot_icon'] ?? '🗓️').toString();

    if (visible.isEmpty) {
      children.add(
        _inlineEmpty(context, node['empty']) ??
            _child(context, {
              'type': 'EmptyState',
              'icon': slotIcon,
              'title': ownerView
                  ? 'No openings yet'
                  : 'No open times right now',
              // Where the host actually adds one (walk, Journey 35: "Add one
              // above" over nothing): the board's own add row, else the list
              // editor under it – which waits until Make it yours is saved.
              'subtitle': !ownerView
                  ? 'Check back soon.'
                  : (addAction != null && addBind != null)
                      ? 'Add one above.'
                      : EditScope.of(context)
                          ? 'Save, then add them with Edit list under it.'
                          : 'Add them with Edit list below.',
            }, 1),
      );
    } else {
      for (var i = 0; i < visible.length; i++) {
        final s = visible[i];
        final label = _slotTitle(s, labelKey, node['at_key']?.toString());
        final isA = avail(s);
        final isMine = !ownerView && mine(s);
        // Fire the WHOLE slot as the payload so any wired action can read any
        // field ($action_payload.id to match, .customer_token to notify, …).
        final payload = Map<String, dynamic>.from(s);

        Map<String, dynamic> withPayload(Map a) {
          final m = Map<String, dynamic>.from(a);
          m.putIfAbsent('action_payload', () => payload);
          return m;
        }

        final actions = <Map<String, dynamic>>[];
        if (ownerView) {
          if (isA) {
            for (final a in openActions) actions.add(withPayload(a));
            if (deleteAction != null) {
              actions.add({
                'label': node['delete_label'] ?? 'Delete',
                'action_id': deleteAction,
                'action_payload': payload,
                'tone': 'danger',
                'confirm': 'Remove this opening?',
              });
            }
          } else {
            if (bookedAction != null) {
              actions.add({
                'label': bookedLabel,
                'action_id': bookedAction,
                'action_payload': payload,
              });
            }
            for (final a in bookedActions) actions.add(withPayload(a));
            if (freeAction != null) {
              actions.add({
                'label': node['free_label'] ?? 'Free up',
                'action_id': freeAction,
                'action_payload': payload,
                'confirm':
                    'Reopen this slot? The booking details will be cleared.',
              });
            }
          }
        } else if (isMine) {
          if (releaseAction != null) {
            actions.add({
              'label': node['release_label'] ?? 'Cancel booking',
              'action_id': releaseAction,
              'action_payload': payload,
              'confirm': 'Cancel this booking? The time opens up for someone else.',
            });
          }
        } else if (isA && bookAction != null && !atLimit && !notGoing) {
          final book = <String, dynamic>{
            'label': node['book_label'] ?? 'Book',
            'action_id': bookAction,
            'action_payload': payload,
          };
          if (requires != null) book['requires'] = requires;
          actions.add(book);
        }

        String subtitle;
        if (ownerView && !isA && bookedFields.isNotEmpty) {
          subtitle = bookedFields
              .map((f) => '${s[f] ?? ''}')
              .where((v) => v.isNotEmpty)
              .join(' · ');
          if (subtitle.isEmpty) subtitle = 'Booked';
        } else if (isMine) {
          subtitle = 'Booked for you';
        } else {
          subtitle = isA ? 'Open' : 'Booked';
        }

        final rowNode = <String, dynamic>{
          'type': 'ListRow',
          'icon': slotIcon,
          'title': label,
          // Two lines before it cuts: a time written at the end of a long
          // label ("Reset consultation · 6:30 PM") was lost on a device
          // (MANUAL-LIFECYCLE-AUDIT Journey 49).
          '__title_lines': 2,
          'subtitle': subtitle,
          'tone': isA || isMine ? 'accent' : 'muted',
        };
        // The booker's own row carries no badge: "Booked for you" says it,
        // and a badge beside the action split the row's right-hand share in
        // two, so Cancel booking broke as "Cancel / bookin / g" on a device
        // (MANUAL-LIFECYCLE-AUDIT F34).
        if (!isMine) rowNode['trailing_badge'] = isA ? 'Open' : 'Booked';
        if (actions.isNotEmpty) rowNode['actions'] = actions;

        children.add(
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: _child(context, rowNode, 100 + i),
          ),
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  bool _slotHasWeekday(String slot) {
    final day = slot.split('|').first.trim().toLowerCase();
    return _RenderNode._slotDows.any(day.startsWith);
  }

  Widget _availabilityGrid(BuildContext context) {
    final tok = t(context);
    final marks = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    final days = StateResolver.resolveList(
      node['days'],
      state,
    ).map((d) => '$d').where((d) => d.isNotEmpty).toList();
    final times = StateResolver.resolveList(
      node['times'],
      state,
    ).map((x) => '$x').where((x) => x.isNotEmpty).toList();
    if (days.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    // CROSS-EVENT AVAILABILITY — days this viewer already has something on.
    //
    // `$commitments` is mounted per socket and holds only the VIEWER's own
    // events, so there is no permission test here: nobody is ever handed
    // anybody else's diary to render.
    //
    // Matched on the leading word of the column, which is the same test
    // `_slotHasWeekday` makes before offering the host a lock — the grid
    // cannot read a day one way for the lock and another way for this.
    //
    // WHAT THE GRID IS CHOOSING decides what counts (walk, Sep 22). The
    // server sends a DATED commitment's weekday too, and matching on it alone
    // greyed "Sat" for months over one Saturday. A repeating event's grid
    // picks a standing slot, so only another standing slot (a weekly
    // commitment, which has no date) collides with it. A one-off's grid picks
    // an evening in the days ahead, so a dated commitment counts only when it
    // falls in the coming week.
    final repeating = StateResolver.resolveString(r'$context.event.lifecycle', state) == 'recurring';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final busyByDay = <int, String>{};
    for (final c in StateResolver.resolveList(r'$commitments', state)) {
      if (c is! Map) continue;
      final dow = '${c['dow'] ?? ''}'.toLowerCase();
      if (dow.isEmpty) continue;
      final on = '${c['date'] ?? ''}';
      final onDay = on.length >= 10 ? DateTime.tryParse(on.substring(0, 10)) : null;
      if (onDay != null) {
        if (repeating) continue;
        final ahead = onDay.difference(today).inDays;
        if (ahead < 0 || ahead >= 7) continue;
      }
      for (var i = 0; i < days.length; i++) {
        if (busyByDay.containsKey(i)) continue;
        final token = days[i].split('|').first.trim().toLowerCase();
        if (token.startsWith(dow)) busyByDay[i] = '${c['title'] ?? ''}';
      }
    }

    // GREYED, AND STILL TAPPABLE. People double-book on purpose — a school
    // concert and a book club on the same Thursday is a choice somebody is
    // allowed to make, and an instrument that refused the mark would be
    // asserting something about their evening it cannot know.
    Widget dayLabel(int i, {TextAlign? align}) {
      final busy = busyByDay.containsKey(i);
      return Text(
        days[i],
        textAlign: align,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: busy
            ? tok.bodyStyle('xs', weight: 'semibold', color: tok.textFaint)
            : tok.bodyStyle('xs', weight: 'semibold'),
      );
    }

    final slotField = (node['slot_field'] ?? 'slot').toString();
    final nameField = (node['name_field'] ?? 'name').toString();
    final memberField = (node['member_field'] ?? 'member').toString();
    final markAction = node['mark_action'] as String?;
    final unmarkAction = node['unmark_action'] as String?;
    final callerId = '${StateResolver.resolve(r'$context.caller_id', state) ?? ''}';

    // slot id: "<day> | <time>", or the day alone in a day-only grid.
    String slotId(String day, String? time) =>
        time == null ? day : '$day | $time';

    // Per-slot rollup: distinct members, the caller's membership, the names.
    final bySlot = <String, Set<String>>{};
    final namesBySlot = <String, List<String>>{};
    final mineBySlot = <String>{};
    for (final m in marks) {
      final slot = '${m[slotField] ?? ''}';
      if (slot.isEmpty) continue;
      // A mark with no member id still counts (falls back to its name), so a
      // roster-managed or legacy row never renders as zero.
      final member = '${m[memberField] ?? m['created_by'] ?? m[nameField] ?? ''}';
      bySlot.putIfAbsent(slot, () => <String>{}).add(member);
      final name = '${m[nameField] ?? ''}';
      if (name.isNotEmpty) {
        namesBySlot.putIfAbsent(slot, () => <String>[]).add(name);
      }
      if (callerId.isNotEmpty && member == callerId) mineBySlot.add(slot);
    }

    // Denominator: explicit "total" wins; else the distinct members seen
    // anywhere in the marks (an honest floor — grows as people join in).
    final totalRaw = StateResolver.resolve(node['total'], state);
    final everyone = <String>{for (final s in bySlot.values) ...s};
    var denom = totalRaw is num
        ? totalRaw.toInt()
        : (int.tryParse('${totalRaw ?? ''}') ?? everyone.length);
    if (denom < 1) denom = 1;
    var maxCount = 0;
    String? bestSlot;
    bySlot.forEach((slot, members) {
      if (members.length > maxCount) {
        maxCount = members.length;
        bestSlot = slot;
      }
    });

    void toggle(String slot) {
      final mine = mineBySlot.contains(slot);
      final actionId = mine ? unmarkAction : markAction;
      if (actionId == null) return;
      onAction?.call(actionId, {
        'slot': slot,
        'mark_id': '$slot|$callerId',
      });
    }

    Widget cell(String slot, {bool expand = true}) {
      final count = bySlot[slot]?.length ?? 0;
      final mine = mineBySlot.contains(slot);
      final frac = denom > 0 ? (count / denom).clamp(0.0, 1.0) : 0.0;
      final bgColor = Color.lerp(tok.surfaceAlt, tok.accent, frac * 0.85)!;
      final hot = frac > 0.55;
      final names = namesBySlot[slot] ?? const <String>[];
      final box = InkWell(
        borderRadius: tok.brFor('control'),
        onTap: (markAction != null || unmarkAction != null)
            ? () => toggle(slot)
            : null,
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: tok.brFor('control'),
            border: Border.all(
              color: mine ? tok.accentStrong : tok.hairline,
              width: mine ? 2 : 1,
            ),
          ),
          child: Text(
            count > 0 ? '$count' : '',
            style: tok.bodyStyle(
              'sm',
              weight: 'semibold',
              color: hot ? tok.onAccent : tok.textMuted,
            ),
          ),
        ),
      );
      final wrapped = names.isEmpty
          ? box
          : Tooltip(message: names.join(', '), child: box);
      return expand ? Expanded(child: wrapped) : wrapped;
    }

    final children = <Widget>[];
    final title = StateResolver.resolveString(node['title'], state);
    if (title.isNotEmpty) {
      children.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('snug')),
          child: Text(title, style: tok.headingStyle('h4')),
        ),
      );
    }
    if (bestSlot != null && maxCount > 0) {
      children.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('snug')),
          child: Text(
            'Best so far: $bestSlot – $maxCount/$denom',
            style: tok.bodyStyle('sm', weight: 'medium', color: tok.accentInk),
          ),
        ),
      );

      // THE HOST'S LOCK-IN. Until this existed the grid could find the answer
      // and not apply it: four of four on a Wednesday, and the page's own copy
      // asking a human to go and set the cadence elsewhere. The reserved
      // __slot_lock__ intent hands the slot to the platform, which reads its
      // DAY, writes the weekly cadence and mirrors the slot into the declared
      // slot_target. Offered only to the owner, and only when the column is a
      // weekday — a grid of times on ONE day has nothing that repeats, and a
      // button that always refuses is worse than no button.
      final isOwner = _hostViewer(state);
      if (isOwner && _slotHasWeekday(bestSlot!)) {
        children.add(
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('snug')),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: () => _showConfirm(
                  context,
                  {
                    'title': 'Settle on $bestSlot?',
                    'message':
                        'This event starts repeating weekly on $bestSlot. '
                        'The countdown and the reminders follow it from now on.',
                    'confirm_label': 'Settle it',
                  },
                  () => onAction?.call('__slot_lock__', {'slot': bestSlot}),
                ),
                icon: const Icon(Icons.event_repeat, size: 18),
                label: const Text('Settle it'),
              ),
            ),
          ),
        );
      }
    }

    const timeColWidth = 76.0;
    if (times.isEmpty) {
      // Day-only strip: one tappable chip-cell per day.
      children.add(
        Row(
          children: [
            for (var i = 0; i < days.length; i++) ...[
              if (i > 0) SizedBox(width: tok.space('tight')),
              Expanded(
                child: Column(
                  children: [
                    dayLabel(i),
                    SizedBox(height: tok.space('xtight')),
                    cell(slotId(days[i], null), expand: false),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    } else {
      children.add(
        Row(
          children: [
            const SizedBox(width: timeColWidth),
            for (var i = 0; i < days.length; i++)
              Expanded(child: dayLabel(i, align: TextAlign.center)),
          ],
        ),
      );
      for (final time in times) {
        children.add(SizedBox(height: tok.space('xtight')));
        children.add(
          Row(
            children: [
              SizedBox(
                width: timeColWidth,
                child: Text(
                  time,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
              ),
              for (var i = 0; i < days.length; i++) ...[
                if (i > 0) SizedBox(width: tok.space('xtight')),
                cell(slotId(days[i], time)),
              ],
            ],
          ),
        );
      }
    }

    // THE REASON, not just the grey. "You can't have Thursday" is an
    // instruction; "you're at Priya's birthday" is something a person can
    // weigh — and it is their own event, so naming it to them tells them
    // nothing they did not already know.
    if (busyByDay.isNotEmpty) {
      final notes = <String>[];
      for (final e in busyByDay.entries) {
        final why = e.value.isEmpty ? 'another event' : e.value;
        final line = "You're at $why on ${days[e.key]}";
        if (!notes.contains(line)) notes.add(line);
      }
      children.add(SizedBox(height: tok.space('snug')));
      children.add(
        Text(
          notes.join(' · '),
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
      );
    }

    // Legend: what a tap does + what the shading means.
    children.add(SizedBox(height: tok.space('snug')));
    children.add(
      Text(
        (markAction != null || unmarkAction != null)
            ? 'Tap the times that work for you – darker means more people can make it.'
            : 'Darker means more people can make it.',
        style: tok.bodyStyle('xs', color: tok.textFaint),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  // ==========================================================================
  // Bracket: a knockout tournament in one node. The renderer OWNS the
  // topology — pairings come from "entrants" in seed order (byes are
  // auto-inserted for a non-power-of-two field and advance silently),
  // decided matches from results rows {match_id, winner}, and the champion
  // banner appears when the final is decided. Tapping an entrant in a
  // decidable match fires advance_action with {match_id, winner, round};
  // the doctrine wires it as an array_push with unique_by "match_id"
  // (claim-if-free), so a decided match can't be double-written. Match ids
  // are deterministic ("r1m0", "r2m1", …) — stable across renders as long
  // as the entrant list keeps its order.
  // ==========================================================================
  Widget _bracket(BuildContext context) {
    final tok = t(context);
    // TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): `from_rsvp` draws everyone –
    // or every team – GOING first, then the names a host adds on the night.
    // The draw is who's coming: a Can't or a waitlisted guest is never in
    // it. Each going answer reads as its team ("Cup Runneth Over", else
    // "Mia & Kit") and is known by its member key. The server reads the same
    // rows the same way (Autogenesis.BracketGate).
    final going = node['from_rsvp'] == true
        ? StateResolver.resolveList(r'$rsvp.going', state).whereType<Map>().toList()
        : const <Map>[];
    final drawn = <Map<String, String>>[
      for (final r in going)
        {'name': '${r['team'] ?? r['name'] ?? ''}'.trim(), 'id': '${r['key'] ?? ''}'.trim()},
      for (final e in StateResolver.resolveList(node['entrants'] ?? node['entrants_source'], state))
        e is Map
            ? {'name': '${e['name'] ?? e['label'] ?? ''}'.trim(), 'id': '${e['user_id'] ?? ''}'.trim()}
            : {'name': '$e'.trim(), 'id': ''},
    ].where((e) => e['name']!.isNotEmpty).toList();
    final entrants = [for (final e in drawn) e['name']!];
    if (entrants.length < 2) {
      return _inlineEmpty(context, node['empty']) ??
          _child(context, {
            'type': 'EmptyState',
            'icon': '🏆',
            'title': 'Bracket needs at least two entrants',
            'subtitle': 'Add names to draw the rounds.',
          }, 1);
    }
    final results = StateResolver.resolveList(
      node['results_source'],
      state,
    ).whereType<Map>().toList();
    final advanceAction = node['advance_action'] as String?;

    // WHO RECORDS A WINNER (TOURNAMENT-AND-MONEY-RULINGS §2; the server's
    // half is Autogenesis.BracketGate). "players", the default: the two sides
    // of a match – known by the user_id their entry row carries – and the
    // hosts. "anyone" is how every bracket worked before; "hosts" is the
    // hosting team alone. Walk, Journey 33: Mia crowned herself from her own
    // device at a bar with a prize.
    final recordedBy = '${node['recorded_by'] ?? 'players'}';
    final ctx = state[r'$context'];
    final viewerIsHost = ctx is Map && (ctx['is_host'] == true || ctx['is_owner'] == true);
    final caller = ctx is Map ? '${ctx['caller_id'] ?? ''}' : '';
    final idsOf = <String, Set<String>>{};
    for (final e in drawn) {
      if (e['id']!.isNotEmpty) idsOf.putIfAbsent(e['name']!, () => <String>{}).add(e['id']!);
    }
    bool mayRecord(String a, String b) => switch (recordedBy) {
          'anyone' => true,
          'hosts' => viewerIsHost,
          _ => viewerIsHost ||
              (caller.isNotEmpty &&
                  ((idsOf[a]?.contains(caller) ?? false) || (idsOf[b]?.contains(caller) ?? false))),
        };
    // Every result recorded at each position. A result decides its match only
    // for the two sides it was played between (MANUAL-LIFECYCLE-AUDIT F94,
    // Journey 70: a losing semifinalist withdrew, the field became two, and
    // the old semifinal's result crowned an unplayed final). A row from before
    // results named their `loser` counts by its winner alone. Mirrors
    // `BracketGate.decided_between/3`.
    final decided = <String, List<Map>>{};
    for (final r in results) {
      if ('${r['match_id'] ?? ''}'.isNotEmpty && '${r['winner'] ?? ''}'.isNotEmpty) {
        (decided['${r['match_id']}'] ??= []).add(r);
      }
    }
    String? decidedBetween(String id, String a, String b) {
      for (final r in decided[id] ?? const <Map>[]) {
        final w = '${r['winner'] ?? ''}'.trim();
        final l = '${r['loser'] ?? ''}'.trim();
        if (w != a && w != b) continue;
        if (l.isEmpty || l == (w == a ? b : a)) return w;
      }
      return null;
    }

    // Pad the field to the next power of two with byes (null slots).
    var size = 2;
    while (size < entrants.length) size *= 2;
    final seeds = List<String?>.of(entrants, growable: true);
    while (seeds.length < size) seeds.add(null);

    // rounds[r] = the participants entering round r (nulls are byes/undecided).
    // `open[r]` says which of those nulls is a BYE – a slot nobody can ever
    // fill (padding in round one, or a match of two byes). Any other null is
    // a match not played yet, and the side facing it waits: a bye advances
    // a team silently, an unplayed semifinal never does. Walk, Journey 33
    // (Oct 3 2026): three teams in the draw crowned the bye team champion
    // before a cup was thrown – the final read "– · Sam Ortiz ✓".
    final rounds = <List<String?>>[seeds];
    final byes = <List<bool>>[[for (final s in seeds) s == null]];
    final roundCount = _RenderNode._bracketRoundCount(size);
    for (var r = 0; r < roundCount; r++) {
      final entering = rounds[r];
      final advancing = <String?>[];
      final advancingBye = <bool>[];
      for (var m = 0; m < entering.length ~/ 2; m++) {
        final a = entering[m * 2];
        final b = entering[m * 2 + 1];
        final aBye = byes[r][m * 2];
        final bBye = byes[r][m * 2 + 1];
        final id = 'r${r + 1}m$m';
        String? winner;
        advancingBye.add(aBye && bBye);
        if (a != null && b == null && bBye) {
          winner = a; // bye
        } else if (a == null && b != null && aBye) {
          winner = b; // bye
        } else if (a != null && b != null) {
          // A result between other sides is stale (the entrant list changed)
          // — ignore it rather than advancing a ghost.
          winner = decidedBetween(id, a, b);
        }
        advancing.add(winner);
      }
      rounds.add(advancing);
      byes.add(advancingBye);
    }
    final champion = rounds.last.first;

    final labels =
        (node['round_labels'] as List?)?.map((e) => '$e').toList() ??
        const <String>[];
    String roundLabel(int r) {
      if (r < labels.length) return labels[r];
      final remaining = roundCount - r;
      if (remaining == 1) return 'Final';
      if (remaining == 2) return 'Semifinals';
      if (remaining == 3) return 'Quarterfinals';
      return 'Round ${r + 1}';
    }

    Widget entrantRow(String? name, String matchId, int round, String? winner,
        String? other) {
      final isWinner = winner != null && name == winner;
      final isLoser = winner != null && name != null && name != winner;
      // Decidable: both entrants known, nobody advanced yet, action wired.
      final decidable = advanceAction != null &&
          winner == null &&
          name != null &&
          other != null &&
          mayRecord(name, other);
      final row = Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('tight'),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                name ?? '–',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle(
                  'sm',
                  weight: isWinner ? 'bold' : 'medium',
                  color: name == null
                      ? tok.textFaint
                      : isWinner
                          ? tok.accentInk
                          : isLoser
                              ? tok.textFaint
                              : tok.text,
                ),
              ),
            ),
            if (isWinner)
              Icon(Icons.check_circle, size: 14, color: tok.accentInk),
          ],
        ),
      );
      if (!decidable) return row;
      return InkWell(
        onTap: () => onAction?.call(advanceAction, {
          'match_id': matchId,
          'winner': name,
          'loser': other,
          // This position between these two sides: what makes a result one
          // write (the page's unique_by), never one per position.
          'pairing': '$matchId|${([name, other]..sort()).join('|')}',
          'round': round,
        }),
        child: row,
      );
    }

    const matchWidth = 168.0;
    final matchHeight = 76.0 + tok.space('snug');
    final columnHeight = (rounds[0].length ~/ 2) * matchHeight;

    final columns = <Widget>[];
    for (var r = 0; r < roundCount; r++) {
      final entering = rounds[r];
      final matches = <Widget>[];
      for (var m = 0; m < entering.length ~/ 2; m++) {
        final a = entering[m * 2];
        final b = entering[m * 2 + 1];
        final id = 'r${r + 1}m$m';
        final winner = rounds[r + 1][m];
        matches.add(
          Container(
            width: matchWidth,
            decoration: BoxDecoration(
              color: tok.surface,
              borderRadius: tok.brFor('control'),
              border: Border.all(
                color: winner != null ? tok.hairline : tok.border,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                entrantRow(a, id, r + 1, winner, b),
                Divider(height: 1, color: tok.hairline),
                entrantRow(b, id, r + 1, winner, a),
              ],
            ),
          ),
        );
      }
      columns.add(
        Padding(
          padding: EdgeInsets.only(right: tok.space('normal')),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                roundLabel(r),
                style: tok.bodyStyle('xs', weight: 'semibold',
                    color: tok.textMuted),
              ),
              SizedBox(height: tok.space('tight')),
              SizedBox(
                height: columnHeight,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: matches,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final children = <Widget>[];
    final title = StateResolver.resolveString(node['title'], state);
    if (title.isNotEmpty) {
      children.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('snug')),
          child: Text(title, style: tok.headingStyle('h4')),
        ),
      );
    }
    if (champion != null) {
      children.add(
        Container(
          width: double.infinity,
          margin: EdgeInsets.only(bottom: tok.space('snug')),
          padding: tok.pad('snug'),
          decoration: BoxDecoration(
            color: tok.accentSoft,
            borderRadius: tok.brFor('control'),
            border: Border.all(color: tok.accent.withOpacity(0.3)),
          ),
          child: Text(
            '🏆 $champion',
            textAlign: TextAlign.center,
            style: tok.bodyStyle('md', weight: 'bold', color: tok.accentInk),
          ),
        ),
      );
    }
    children.add(
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: columns,
        ),
      ),
    );
    // Who taps a winner, said once under the rounds while any match is open.
    if (advanceAction != null && champion == null && recordedBy != 'anyone') {
      children.add(
        Padding(
          padding: EdgeInsets.only(top: tok.space('tight')),
          child: Text(
            recordedBy == 'hosts'
                ? 'The hosts record the winners.'
                : 'The two sides playing tap the winner – or a host.',
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  // ==========================================================================
  // CALLOUT — titled info band (tone-colored). Richer than Alert: has children.
  // ==========================================================================
  Widget _callout(BuildContext context) {
    final tok = t(context);
    // An undeclared callout wears the EVENT's colour (walk, Journeys 35–36:
    // a fixed blue was the one thing on a moss-and-orange race, or a
    // terracotta meal train, that looked borrowed). Blue stays a choice.
    final tone = _resolveTone(node, fallback: 'accent');
    final c = tok.toneColor(tone);
    return Container(
      padding: EdgeInsets.all(tok.space('normal')),
      decoration: BoxDecoration(
        color: tok.toneSoft(tone),
        borderRadius: tok.brFor('card'),
        border: Border(left: BorderSide(color: c, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _safeRow([
            if (node['icon'] != null) ...[
              Icon(_iconData(node['icon'] as String), size: 18, color: tok.inkOrText(c)),
              SizedBox(width: tok.space('tight')),
            ],
            if (node['title'] != null)
              Expanded(
                child: _maybeEditableText(
                  context,
                  display: StateResolver.resolveString(node['title'], state),
                  style: tok.bodyStyle(
                    'md',
                    weight: 'bold',
                    color: tok.toneText(tone),
                  ),
                  expr: node['title'],
                  slot: 'title',
                ),
              ),
          ]),
          if (node['children'] != null) ...[
            SizedBox(height: tok.space('tight')),
            ..._children(context),
          ] else if (node['content'] != null) ...[
            SizedBox(height: tok.space('tight')),
            _maybeEditableText(
              context,
              display: StateResolver.resolveString(node['content'], state),
              style: tok.bodyStyle('sm', color: tok.text),
              expr: node['content'],
              slot: 'content',
            ),
          ],
        ],
      ),
    );
  }

  // ==========================================================================
  // SKELETON — loading placeholder. "lines" (default 3) or "variant":"card".
  // ==========================================================================
  Widget _skeleton(BuildContext context) {
    final tok = t(context);
    final variant = node['variant'] as String? ?? 'text';
    final base = tok.surfaceInset;
    final highlight = tok.isDark
        ? Color.alphaBlend(Colors.white.withOpacity(0.10), base)
        : Color.alphaBlend(Colors.white.withOpacity(0.65), base);
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: base,
        borderRadius: BorderRadius.circular(tok.radiusFor('control')),
      ),
    );

    Widget content;
    if (variant == 'card') {
      content = Container(
        padding: EdgeInsets.all(tok.space('normal')),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            bar(double.infinity, 120),
            SizedBox(height: tok.space('snug')),
            bar(180, 14),
            SizedBox(height: tok.space('tight')),
            bar(120, 12),
          ],
        ),
      );
    } else {
      final lines = _optInt(node['lines']) ?? 3;
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < lines; i++) ...[
            bar(i == lines - 1 ? 160 : double.infinity, 12),
            if (i != lines - 1) SizedBox(height: tok.space('tight')),
          ],
        ],
      );
    }

    // Animated sweep so the placeholder reads as "loading", not "broken".
    return _Shimmer(base: base, highlight: highlight, child: content);
  }

  // ==========================================================================
  // STEPS — horizontal process indicator (distinct from Stepper input).
  // steps: ["Cart","Shipping","Pay"], "current": index (0-based, bind or int).
  // ==========================================================================
  Widget _steps(BuildContext context) {
    final tok = t(context);
    final steps =
        (node['steps'] as List?)
            ?.map((s) => StateResolver.resolveString(s, state))
            .toList() ??
        [];
    final rawCurrent = StateResolver.resolve(node['current'], state);
    final current = (rawCurrent is num ? rawCurrent.toInt() : 0);

    return _safeRow([
      for (var i = 0; i < steps.length; i++) ...[
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: i <= current ? tok.accent : tok.surfaceInset,
                shape: BoxShape.circle,
              ),
              child: i < current
                  ? Icon(Icons.check, size: 15, color: tok.onAccent)
                  : Text(
                      '${i + 1}',
                      style: tok.bodyStyle(
                        'sm',
                        color: i <= current ? tok.onAccent : tok.textMuted,
                      ),
                    ),
            ),
            SizedBox(height: tok.space('xtight')),
            Text(
              steps[i],
              style: tok.bodyStyle(
                'sm',
                color: i <= current ? tok.textStrong : tok.textMuted,
              ),
            ),
          ],
        ),
        if (i != steps.length - 1)
          Expanded(
            child: Container(
              height: 2,
              margin: EdgeInsets.symmetric(horizontal: tok.space('tight')),
              color: i < current ? tok.accent : tok.border,
            ),
          ),
      ],
    ]);
  }

  // ==========================================================================
  // BREADCRUMBS — items: [{"label","action_id"?}]; last is current (no link).
  // ==========================================================================
  Widget _breadcrumbs(BuildContext context) {
    final tok = t(context);
    final items = (node['items'] as List?)?.whereType<Map>().toList() ?? [];
    final row = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final last = i == items.length - 1;
      final label = StateResolver.resolveString(items[i]['label'], state);
      final actionId = items[i]['action_id'] as String?;
      row.add(
        (actionId != null && !last)
            ? InkWell(
                onTap: () => onAction?.call(
                  actionId,
                  StateResolver.resolve(items[i]['action_payload'], state),
                ),
                child: Text(
                  label,
                  style: tok.bodyStyle('sm', color: tok.accentInk),
                ),
              )
            : Text(
                label,
                style: tok.bodyStyle(
                  'sm',
                  color: last ? tok.textStrong : tok.textMuted,
                ),
              ),
      );
      if (!last) {
        row.add(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tok.space('xtight')),
            child: Icon(Icons.chevron_right, size: 15, color: tok.textFaint),
          ),
        );
      }
    }
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: row);
  }

  // ==========================================================================
  // SIDEBAR — persistent left nav + content. nav items dispatch actions.
  // "items":[{"label","icon","action_id","active"?}], child "children" = body.
  // ==========================================================================
  Widget _sidebar(BuildContext context) {
    final tok = t(context);
    final items = (node['items'] as List?)?.whereType<Map>().toList() ?? [];
    final width = _optDouble(node['width']) ?? 220;
    final wide = isWide(context);

    final nav = Container(
      width: wide ? width : null,
      padding: EdgeInsets.all(tok.space('snug')),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('surface'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [for (final it in items) _navItem(context, it)],
      ),
    );

    final body = Expanded(
      child: Padding(
        padding: EdgeInsets.only(left: wide ? tok.space('normal') : 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _children(context),
        ),
      ),
    );

    // On narrow screens stack nav above content; on wide, side-by-side.
    return wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [nav, body],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              nav,
              SizedBox(height: tok.space('normal')),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _children(context),
              ),
            ],
          );
  }

  Widget _navItem(BuildContext context, Map it) {
    final tok = t(context);
    final active = StateResolver.resolveBool(it['active'], state);
    final actionId = it['action_id'] as String?;
    return InkWell(
      onTap: actionId == null
          ? null
          : () => onAction?.call(
              actionId,
              StateResolver.resolve(it['action_payload'], state),
            ),
      borderRadius: tok.brFor('control'),
      child: Container(
        width: double.infinity,
        margin: EdgeInsets.only(bottom: tok.space('xtight')),
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('tight'),
        ),
        decoration: BoxDecoration(
          color: active ? tok.accentSoft : Colors.transparent,
          borderRadius: tok.brFor('control'),
        ),
        child: _safeRow([
          if (it['icon'] != null) ...[
            Icon(
              _iconData(it['icon'] as String),
              size: 18,
              color: active ? tok.toneText('accent') : tok.textMuted,
            ),
            SizedBox(width: tok.space('tight')),
          ],
          Expanded(
            child: Text(
              StateResolver.resolveString(it['label'], state),
              style: tok.bodyStyle(
                'md',
                color: active ? tok.toneText('accent') : tok.text,
                weight: active ? 'bold' : null,
              ),
            ),
          ),
        ]),
      ),
    );
  }

  // ==========================================================================
  // NAVBAR — the persistent app-shell navigation. items:[{label, icon, screen,
  // roles?}] each map to a SCREEN; tapping switches the per-client active screen
  // ($local.__screen__) with no wiring. RESPONSIVE by contract: a bottom tab bar
  // on narrow (native mobile) and a centered pill nav on wide (web). Place it as
  // the last child of every screen's Page so the whole app shares one shell.
  // Role-gate a tab (e.g. an admin "Manage") with "roles":["owner"].
  // ==========================================================================
  Widget _navBar(BuildContext context) {
    final tok = t(context);
    final items = StateResolver.resolveList(
      node['items'],
      state,
    ).whereType<Map>().where(_navItemAllowed).toList();
    if (items.isEmpty) return const SizedBox.shrink();

    final current = StateResolver.resolveString(r'$local.__screen__', state);
    bool isActive(Map it) {
      final s = it['screen']?.toString() ?? '';
      return s.isNotEmpty && s == current;
    }

    void go(Map it) {
      final s = it['screen']?.toString();
      // Switch the per-client active screen through the SAME $local.__screen__
      // key the renderer reads — works identically on web and native, no host
      // navigate action required.
      if (s != null && s.isNotEmpty) _emitInput('__screen__', s);
    }

    // "layout" forces a form when the HOST pins the shell: "bar" (bottom) on
    // mobile, "rail" (left) on desktop. Absent → infer from width (in-content
    // use): bottom bar on narrow, centered pill on wide.
    final forced = node['layout']?.toString();

    // RAIL → a fixed vertical left rail (host-pinned desktop): icon over label,
    // the active item filled with the soft accent.
    if (forced == 'rail') {
      Widget railCell(Map it) {
        final active = isActive(it);
        final color = active ? tok.accentInk : tok.textMuted;
        return _Pressable(
          ephemeral: ephemeral,
          pathKey: '$path#navr#${it['screen']}',
          onTap: () => go(it),
          builder: (_, __) => Container(
            margin: EdgeInsets.symmetric(
              horizontal: tok.space('tight'),
              vertical: tok.space('xtight'),
            ),
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            decoration: BoxDecoration(
              color: active ? tok.accentSoft : Colors.transparent,
              borderRadius: tok.brFor('control'),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_navIcon(it), size: 24, color: color),
                SizedBox(height: tok.space('xtight')),
                Text(
                  StateResolver.resolveString(it['label'], state),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: tok.bodyStyle(
                    'sm',
                    color: color,
                    weight: active ? 'semibold' : null,
                  ),
                ),
              ],
            ),
          ),
        );
      }

      return Container(
        width: kPlatformRailWidth,
        decoration: BoxDecoration(
          color: tok.surface,
          border: Border(right: BorderSide(color: tok.hairline)),
        ),
        child: SafeArea(
          right: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: tok.space('normal')),
              for (final it in items) railCell(it),
            ],
          ),
        ),
      );
    }

    // NARROW / forced "bar" → the FLOATING DOCK: a centered capsule matching
    // the platform shell's nav language, but wearing THIS app's tokens —
    // surface, border, and elevation follow the StyleChoice (brutalist =
    // hard offset shadow + thick border, soft/premium = diffuse glow,
    // minimal/terminal = flat), the corner radius follows the app's radius
    // scale, and the active item gets the soft-accent selection pill. It
    // sits in a TRANSPARENT strip, so the page background shows around it
    // instead of the old full-width surface slab with a hairline top.
    if (forced == 'bar' || !isWide(context)) {
      Widget cell(Map it) {
        final active = isActive(it);
        final color = active ? tok.accentInk : tok.textMuted;
        return Expanded(
          child: _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#nav#${it['screen']}',
            onTap: () => go(it),
            // FULL-BLEED cell fill (no floating chip): the selected cell's
            // background runs edge-to-edge and is clipped into the capsule's
            // rounded corners — same construction as the platform's
            // segmented pill, so the fill always covers completely.
            builder: (_, __) => Container(
              color: active ? tok.accentSoft : Colors.transparent,
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(_navIcon(it), size: 22, color: color),
                  const SizedBox(height: 2),
                  Text(
                    StateResolver.resolveString(it['label'], state),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tok.bodyStyle(
                      'sm',
                      color: color,
                      weight: active ? 'semibold' : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // Capsule corners scale with the app's radius choice, floored so a
      // sharp-scale dock still reads as a floating object, not a torn strip.
      final capsuleRadius = tok.radius == RadiusScale.sharp
          ? 10.0
          : tok.radiusFor('card') + 10;

      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: (items.length * 104.0).clamp(240.0, 480.0),
              ),
              child: Container(
                // RENDER-PLAN part 4: a fixed 60 holds a 22px icon over one
                // line of label at 1x. Drawn inside the real event chrome,
                // 33 templates' docks were 8px short at Android's 2.0x text —
                // the icon stays, the label grows — so the dock grows by what
                // the label gains. At 1x it is 60 as before.
                height: 60 +
                    (tok.bodyStyle('sm').fontSize ?? 14) *
                        1.25 *
                        (MediaQuery.textScalerOf(context).scale(1) - 1).clamp(0.0, double.infinity),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: tok.surface,
                  borderRadius: BorderRadius.circular(capsuleRadius),
                  border: Border.all(
                    color: tok.border,
                    width: tok.style == StyleChoice.brutalist ? 2 : 1,
                  ),
                  boxShadow: tok.elevation(3),
                ),
                // Stretch so each cell's fill spans the capsule's full height
                // (a centered Row would leave slivers above/below the fill).
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final it in items) cell(it)],
                ),
              ),
            ),
          ),
        ),
      );
    }

    // WIDE → centered horizontal pill nav (web/desktop): icon + label inline,
    // the active item filled with the soft accent.
    Widget pill(Map it) {
      final active = isActive(it);
      final fg = active ? tok.toneText('accent') : tok.textMuted;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: tok.space('xtight')),
        child: _Pressable(
          ephemeral: ephemeral,
          pathKey: '$path#navw#${it['screen']}',
          onTap: () => go(it),
          builder: (_, __) => Container(
            padding: EdgeInsets.symmetric(
              horizontal: tok.space('normal'),
              vertical: tok.space('tight'),
            ),
            decoration: BoxDecoration(
              color: active ? tok.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (it['icon'] != null) ...[
                  Icon(_iconData(it['icon'].toString()), size: 18, color: fg),
                  SizedBox(width: tok.space('tight')),
                ],
                Text(
                  StateResolver.resolveString(it['label'], state),
                  style: tok.bodyStyle(
                    'sm',
                    color: active ? tok.toneText('accent') : tok.text,
                    weight: active ? 'semibold' : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
      decoration: BoxDecoration(
        color: tok.surface,
        border: Border(bottom: BorderSide(color: tok.hairline)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [for (final it in items) pill(it)],
      ),
    );
  }

  // A nav item with "roles":[...] shows only to viewers holding one of those
  // roles (the HOSTING TEAM is a superuser). No roles → visible to everyone.
  // Mirrors the node-level visible_roles gate.
  //
  // CO-HOSTS PASS, and they have to: 21 corpus templates gate a "Manage" tab
  // "roles":["owner"] while the actions behind it now carry `host_only` (the
  // co-host sweep), so the guard admitted a co-host that the gate then hid —
  // the same mismatch, inverted, that the "pair the gate with the guard"
  // rule exists to prevent. `own_guard` widened its superuser to the hosting
  // team for exactly this reason; this is that call applied to the nav.
  bool _navItemAllowed(Map it) {
    final roles = it['roles'];
    if (roles is! List || roles.isEmpty) return true;
    if (StateResolver.resolveBool(r'$context.is_owner', state) ||
        StateResolver.resolveBool(r'$context.is_host', state)) {
      return true;
    }
    final mine = <String>{};
    final ctx = state[r'$context'];
    if (ctx is Map) {
      final rs = ctx['roles'];
      if (rs is List) mine.addAll(rs.map((e) => '$e'));
      final r0 = ctx['role'];
      if (r0 != null && '$r0'.isNotEmpty) mine.add('$r0');
    }
    final allowed = roles.map((e) => '$e').toSet();
    return mine.any(allowed.contains);
  }

  // ==========================================================================
  // DRAWER / SHEET — slide-in panel toggled by a $local bool ("open" bind).
  // Pure render: when open is false, nothing shows. No new action verb — an
  // action toggles the bound bool.
  // ==========================================================================
  Widget _drawer(BuildContext context) {
    final tok = t(context);
    final open = StateResolver.resolveBool(node['open'], state);
    if (!open) return const SizedBox.shrink();

    final side = node['side'] as String? ?? 'right';
    final width = _optDouble(node['width']) ?? 360;
    final closeAction = node['close_action'] as String?;

    final panel = Container(
      width: width,
      height: double.infinity,
      padding: EdgeInsets.all(tok.space('loose')),
      color: tok.surface,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (node['title'] != null)
              _safeRow(mainAxisAlignment: MainAxisAlignment.spaceBetween, [
                Text(
                  StateResolver.resolveString(node['title'], state),
                  style: tok.headingStyle('h2'),
                ),
                if (closeAction != null)
                  InkWell(
                    onTap: () => onAction?.call(closeAction, null),
                    child: Icon(Icons.close, color: tok.textMuted),
                  ),
              ]),
            SizedBox(height: tok.space('normal')),
            ..._children(context),
          ],
        ),
      ),
    );

    return Positioned.fill(
      child: Stack(
        children: [
          // scrim
          GestureDetector(
            onTap: closeAction == null
                ? null
                : () => onAction?.call(closeAction, null),
            child: Container(color: Colors.black.withOpacity(0.35)),
          ),
          Align(
            alignment: side == 'left'
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: panel,
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // TOOLTIP — wraps a single child with a long-press/hover hint.
  // ==========================================================================
  Widget _tooltip(BuildContext context) {
    final message = StateResolver.resolveString(node['message'], state);
    final kids = _children(context);
    final child = kids.isNotEmpty ? kids.first : const SizedBox.shrink();
    return Tooltip(message: message, child: child);
  }

  /// A nav item ALWAYS gets a glyph. An item that shipped without an "icon"
  /// rendered label-only, breaking the icon-over-label rhythm of the whole bar
  /// (one tab visibly shorter and vertically misaligned from its neighbours).
  /// AstRepair.fix_nav_integrity backfills the prop at generation time; this is
  /// the safety net for builds already in the wild -- fall back to the label,
  /// which _iconData maps by keyword and otherwise resolves to a neutral dot.
  IconData _navIcon(Map it) {
    final raw = it['icon']?.toString().trim() ?? '';
    if (raw.isNotEmpty) return _iconData(raw);
    final label = StateResolver.resolveString(it['label'], state)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    return _iconData(label);
  }

  IconData _iconData(String name) {
    switch (name) {
      // Stock / retail nouns. Absent from the vocabulary before, which is a
      // plausible reason a generator reaching for "inventory" emitted no icon
      // at all rather than a wrong one.
      case 'inventory':
      case 'stock':
      case 'box':
      case 'package':
      case 'supplies':
        return Icons.inventory_2;
      case 'store':
      case 'shop':
      case 'storefront':
      case 'market':
        return Icons.storefront;
      case 'pets':
      case 'paw':
      case 'dog':
      case 'cat':
      case 'animal':
        return Icons.pets;
      case 'medication':
      case 'pill':
      case 'pills':
      case 'meds':
      case 'med':
        return Icons.medication;
      case 'vaccine':
      case 'vaccines':
      case 'syringe':
        return Icons.vaccines;
      case 'water':
      case 'water_drop':
      case 'droplet':
        return Icons.water_drop;
      case 'check':
      case 'check_circle':
      case 'done':
        return Icons.check;
      case 'x':
      case 'close':
      case 'cancel':
        return Icons.close;
      case 'user':
      case 'person':
      case 'profile':
      case 'account':
        return Icons.person;
      case 'users':
      case 'people':
      case 'group':
        return Icons.groups;
      case 'star':
      case 'favorite':
        return Icons.star;
      case 'trophy':
      case 'award':
        return Icons.emoji_events;
      case 'crown':
      case 'winner':
      case 'champion':
        return Icons.workspace_premium;
      case 'history':
      case 'recent':
      case 'log':
      case 'past':
        return Icons.history;
      case 'gift':
      case 'reward':
        return Icons.card_giftcard;
      case 'heart':
      case 'like':
        return Icons.favorite;
      case 'search':
        return Icons.search;
      case 'plus':
      case 'add':
      case 'new':
        return Icons.add;
      case 'minus':
      case 'remove':
        return Icons.remove;
      case 'trash':
      case 'delete':
        return Icons.delete_outline;
      // Common LLM-emitted names that previously fell through to the dot.
      case 'briefcase':
      case 'work':
      case 'portfolio':
        return Icons.work_outline;
      case 'lightbulb':
      case 'bulb':
      case 'idea':
        return Icons.lightbulb_outline;
      case 'target':
      case 'goal':
        return Icons.track_changes;
      case 'rocket':
      case 'launch':
        return Icons.rocket_launch_outlined;
      case 'edit':
      case 'pencil':
        return Icons.edit_outlined;
      case 'settings':
      case 'gear':
      case 'cog':
        return Icons.settings;
      case 'menu':
      case 'more':
      case 'more_vert':
      case 'kebab':
      case 'overflow':
        return Icons.more_vert;
      case 'more_horiz':
        return Icons.more_horiz;
      case 'arrow':
      case 'arrow_forward':
      case 'arrow-right':
      case 'arrow_right':
      case 'chevron_right':
      case 'next':
        return Icons.arrow_forward;
      case 'arrow_back':
      case 'back':
      case 'chevron_left':
      case 'prev':
        return Icons.arrow_back;
      case 'up':
      case 'arrow_up':
      case 'trending_up':
        return Icons.trending_up;
      case 'down':
      case 'arrow_down':
      case 'trending_down':
        return Icons.trending_down;
      case 'home':
        return Icons.home_outlined;
      case 'link':
        return Icons.link;
      case 'share':
        return Icons.ios_share;
      case 'external-link':
      case 'external':
      case 'open':
        return Icons.open_in_new;
      case 'clock':
      case 'time':
      case 'schedule':
        return Icons.schedule;
      case 'bell':
      case 'notification':
      case 'alert':
        return Icons.notifications_none;
      case 'calendar':
      case 'date':
      case 'event':
        return Icons.calendar_today;
      case 'chart':
      case 'bar_chart':
      case 'analytics':
        return Icons.bar_chart;
      case 'dollar':
      case 'money':
      case 'payment':
      case 'cash':
        return Icons.attach_money;
      case 'cart':
      case 'shopping':
      case 'bag':
        return Icons.shopping_bag_outlined;
      case 'tag':
      case 'label':
        return Icons.sell_outlined;
      case 'location':
      case 'pin':
      case 'map':
      case 'place':
        return Icons.place_outlined;
      case 'mail':
      case 'email':
      case 'envelope':
        return Icons.mail_outline;
      case 'phone':
      case 'call':
        return Icons.call_outlined;
      case 'camera':
      case 'photo':
      case 'image':
        return Icons.photo_camera_outlined;
      case 'lock':
      case 'secure':
      case 'private':
        return Icons.lock_outline;
      case 'info':
        return Icons.info_outline;
      case 'warning':
        return Icons.warning_amber_rounded;
      case 'flag':
        return Icons.flag_outlined;
      case 'list':
        return Icons.list;
      case 'grid':
        return Icons.grid_view;
      case 'filter':
        return Icons.filter_list;
      case 'refresh':
      case 'sync':
        return Icons.refresh;
      case 'play':
        return Icons.play_arrow;
      case 'pause':
        return Icons.pause;
      case 'chat':
      case 'message':
      case 'messages':
      case 'comment':
        return Icons.chat_bubble_outline;
      case 'inbox':
        return Icons.inbox;
      case 'scale':
      case 'balance':
        return Icons.balance;
      case 'receipt':
      case 'invoice':
      case 'bill':
        return Icons.receipt_long;
      case 'restaurant':
      case 'food':
      case 'dining':
        return Icons.restaurant;
      case 'board':
      case 'kanban':
        return Icons.view_column;
      case 'folder':
      case 'directory':
        return Icons.folder_outlined;
      case 'book':
      case 'journal':
      case 'notebook':
      case 'diary':
      case 'read':
        return Icons.menu_book;
      case 'note':
      case 'notes':
      case 'memo':
        return Icons.notes;
      case 'icecream':
      case 'ice_cream':
      case 'dessert':
      case 'treat':
        return Icons.icecream;
      // ------------------------------------------------------------------
      // BREADTH PASS. Every name below is one models reach for constantly that
      // the table did not resolve — so ThemeTokenValidator.repair_icon (whose
      // contract is "anything not known is dropped") DELETED the prop and the
      // affordance shipped with no glyph at all. The vocabulary is cheap to
      // widen and expensive to keep narrow: an unresolved name costs a visibly
      // missing icon, an extra `case` costs one line. When adding here, also
      // add the name to ComponentReference.@icon_names — the parity test
      // asserts both directions, so it will tell you.
      // ------------------------------------------------------------------
      case 'copy':
      case 'duplicate':
      case 'clone':
        return Icons.content_copy;
      case 'download':
      case 'export':
        return Icons.download;
      case 'upload':
      case 'import':
        return Icons.upload;
      case 'send':
      case 'submit':
        return Icons.send;
      case 'print':
      case 'printer':
        return Icons.print;
      case 'sort':
      case 'reorder':
        return Icons.sort;
      case 'key':
      case 'password':
        return Icons.key;
      case 'shield':
      case 'security':
      case 'protected':
        return Icons.shield;
      case 'unlock':
      case 'lock_open':
        return Icons.lock_open;
      case 'eye':
      case 'view':
      case 'visible':
      case 'preview':
        return Icons.visibility;
      case 'eye_off':
      case 'hidden':
      case 'invisible':
        return Icons.visibility_off;
      case 'bookmark':
      case 'save':
      case 'saved':
        return Icons.bookmark;
      case 'globe':
      case 'world':
      case 'web':
      case 'public':
        return Icons.public;
      case 'help':
      case 'question':
      case 'faq':
        return Icons.help_outline;
      case 'error':
      case 'problem':
        return Icons.error_outline;
      case 'fire':
      case 'flame':
      case 'streak':
      case 'hot':
        return Icons.local_fire_department;
      case 'bolt':
      case 'zap':
      case 'lightning':
      case 'energy':
      case 'power':
        return Icons.bolt;
      case 'run':
      case 'running':
      case 'walk':
      case 'fitness':
      case 'exercise':
      case 'workout':
        return Icons.directions_run;
      case 'bike':
      case 'bicycle':
      case 'cycling':
        return Icons.directions_bike;
      case 'car':
      case 'drive':
      case 'vehicle':
      case 'commute':
        return Icons.directions_car;
      // A supporters' coach, a school trip, a shuttle: the closed set had no
      // glyph between a car and a plane, so a page about a bus reached for
      // "commute" and drew a hatchback.
      case 'bus':
      case 'coach':
        return Icons.directions_bus;
      case 'plane':
      case 'flight':
      case 'travel':
      case 'trip':
        return Icons.flight;
      case 'ball':
      case 'sport':
      case 'sports':
      case 'game':
        return Icons.sports_soccer;
      case 'sun':
      case 'sunny':
      case 'weather':
      case 'day':
        return Icons.wb_sunny;
      case 'moon':
      case 'night':
      case 'sleep':
        return Icons.nightlight_round;
      case 'cloud':
      case 'forecast':
        return Icons.cloud;
      case 'temperature':
      case 'thermometer':
      case 'thermostat':
        return Icons.thermostat;
      case 'leaf':
      case 'plant':
      case 'eco':
      case 'garden':
        return Icons.eco;
      case 'coffee':
      case 'cafe':
      case 'drink':
        return Icons.local_cafe;
      case 'bed':
      case 'rest':
        return Icons.bed;
      case 'music':
      case 'song':
      case 'audio':
        return Icons.music_note;
      case 'video':
      case 'movie':
      case 'film':
        return Icons.videocam;
      case 'mic':
      case 'microphone':
      case 'voice':
      case 'record':
        return Icons.mic;
      case 'wallet':
        return Icons.account_balance_wallet;
      case 'bank':
      case 'savings':
        return Icons.account_balance;
      case 'ticket':
      case 'pass':
      case 'admission':
        return Icons.confirmation_number;
      case 'smile':
      case 'mood':
      case 'happy':
        return Icons.mood;
      case 'trending':
      case 'growth':
        return Icons.trending_up;
      case 'expand':
        return Icons.expand_more;
      case 'collapse':
        return Icons.expand_less;
      default:
        return Icons.circle;
    }
  }
}
