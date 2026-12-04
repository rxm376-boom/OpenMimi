part of '../host_desk_sheet.dart';

// The approvals sheet.
// Split out of host_desk_sheet.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in host_desk_sheet.dart.

// ── Approvals: answers waiting on the host (guest privacy "approval") ─────

/// The desk's "wants in" row → a list with Approve / Not now per person,
/// live against the RSVP payload (every decision repaints through
/// rsvp_changed). Approve takes the seat; capacity is checked server-side.
Future<void> showApprovalsSheet(BuildContext context, BuildChannelService svc) {
  return showEventPanel<void>(
    context: context,
    builder: (_) => _ApprovalsSheet(svc: svc),
  );
}

class _ApprovalsSheet extends StatefulWidget {
  const _ApprovalsSheet({required this.svc});
  final BuildChannelService svc;

  @override
  State<_ApprovalsSheet> createState() => _ApprovalsSheetState();
}

class _ApprovalsSheetState extends State<_ApprovalsSheet> {
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    widget.svc.addListener(_onSvc);
  }

  @override
  void dispose() {
    widget.svc.removeListener(_onSvc);
    super.dispose();
  }

  void _onSvc() {
    if (mounted) setState(() {});
  }

  List<Map<String, dynamic>> get _pending {
    final v = widget.svc.rsvp?['pending'];
    return v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  Future<void> _decide(String key, String decision, {bool tell = false}) async {
    setState(() => _busy.add(key));
    final err = await widget.svc.rsvpApprove(key, decision, tell: tell);
    if (!mounted) return;
    setState(() => _busy.remove(key));
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
  }

  /// SETTINGS-PLAN §5: their chip-in arrived – the Paid tick, which under the
  /// chip-in gate is what lets them in (the server checks the room).
  Future<void> _arrived(String key) async {
    setState(() => _busy.add(key));
    final err = await widget.svc.rsvpPaid(key, true);
    if (!mounted) return;
    setState(() => _busy.remove(key));
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _panelTokens(context);
    final ink = t.textStrong;
    final muted = t.textMuted;
    final pending = _pending;
    // UX-AUDIT-5 L4: people already let in who asked to bring more ride the
    // same list, marked with `more`.
    final asks = pending.where((p) => p['more'] == null).length;
    final more = pending.length - asks;
    // SETTINGS-PLAN §5: the ones only their chip-in is holding.
    final chipIns = pending.where((p) => p['chip_in'] == true).length;
    final cost = '${widget.svc.eventDetails['cost_per_person'] ?? ''}'.trim();
    // F65 (Journey 60): the price is PER PERSON, and a row is a party. A
    // pair booked at $95 a head read "$95 chip-in" here while the guest was
    // asked for $190 – the guest's own quote multiplies (`_chipInLine`), so
    // the host's says the same total, and the unit beside it.
    final unit = num.tryParse(cost);
    String money(num v) => v == v.roundToDouble() ? '\$${v.toInt()}' : '\$${v.toStringAsFixed(2)}';
    String chipFor(int party) {
      if (unit == null || unit <= 0) return 'chip-in';
      return party > 1 ? '${money(unit * party)} chip-in for $party (${money(unit)} each)' : '${money(unit)} chip-in';
    }
    int partyOf(Map<String, dynamic> p) => 1 + (int.tryParse('${p['plus_ones'] ?? 0}') ?? 0);
    // The title speaks for every row at once, so it names the price only
    // when every row is one person.
    final price = unit == null || unit <= 0 || pending.any((p) => partyOf(p) > 1) ? '' : '${money(unit)} ';
    // WALK-LOG Journey 32: the room is full – a seat is not the host's to give
    // from here, so the row's button says what would let them in.
    final counts = widget.svc.rsvp?['counts'];
    final capacity = widget.svc.rsvp?['capacity'];
    final left = counts is Map ? counts['spots_left'] : null;
    final full = capacity is num && capacity > 0 && left is num && left <= 0;
    // A chip-in row's own seat is already held inside `spots_left`, so the
    // room is full for THEM only when the seated heads leave no space for
    // their party – the server's own check when the money arrives. Read off
    // `spots_left` alone, the last payer's own hold filled the room and their
    // button turned into "Raise spots" (walk, Journey 35).
    final seated = counts is Map ? counts['headcount'] : null;
    bool fullFor(int party) => capacity is num && capacity > 0 && seated is num && seated + party > capacity;
    // F56 (Journey 58): chip-in AND approval – every unpaid Going holds its
    // seat (`holds`), but Approve stays the host's door, so `chip_in` is off.
    // Two holders filling two spots read the room off `spots_left` and both
    // rows said "Raise spots"; a holder reads it off the seated heads, the
    // same as a chip-in row – as is every row under approval, where who
    // takes the room is the host's choice. The money is its own tick here
    // (Mark paid).
    final approvalGate = widget.svc.rsvp?['privacy'] == 'approval';
    final heldApprovals = pending.where((p) => p['holds'] == true && p['chip_in'] != true).length;
    // The title counts the WHOLE list. "1 person wants in" over four rows –
    // one request and three people asking to bring more – is the host reading
    // two different answers to one question.
    final title = pending.isEmpty
        ? 'Nobody waiting'
        : chipIns == pending.length
            ? (chipIns == 1 ? '1 waiting on their ${price}chip-in' : '$chipIns waiting on their ${price}chip-in')
            : asks == 0
                ? (more == 1 ? '1 person wants to bring more' : '$more people want to bring more')
                : more == 0
                    ? (asks == 1 ? '1 person wants in' : '$asks people want in')
                    : '${pending.length} waiting on you';
    return EventPanelPage(
      title: title,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            chipIns == pending.length && pending.isNotEmpty
                ? 'Check your Venmo, Cash App or PayPal, then tap "It arrived" – that marks them paid and takes their seat. "Not now" is quiet unless you choose to tell them.'
                : heldApprovals > 0
                ? 'Approve takes their seat and unlocks the address, paid or not – their chip-in is its own tick, so tap "Mark paid" when it arrives. "Not now" is quiet unless you choose to tell them.'
                : 'Approve takes their seat and unlocks the address for them. "Not now" is quiet unless you choose to tell them – they see a kind line, nobody else sees a thing.',
            style: TextStyle(fontSize: MimiType.rowLine, color: muted),
          ),
          const SizedBox(height: 12),
          if (pending.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text("Everyone who asked has an answer.", style: TextStyle(fontSize: MimiType.body, color: muted)),
            )
          else
            // ONE CARD, the people split by hairlines.
            EventPanelCard(
              divided: false,
              children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.55),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: pending.length,
                separatorBuilder: (_, __) => Divider(height: 1, thickness: 1, color: t.hairline),
                itemBuilder: (_, i) {
                  final p = pending[i];
                  final key = '${p['key'] ?? ''}';
                  final plus = int.tryParse('${p['plus_ones'] ?? 0}') ?? 0;
                  final note = '${p['note'] ?? ''}';
                  final busy = _busy.contains(key);
                  final name = '${p['name'] ?? 'Guest'}';
                  final more = p['more'] is num ? (p['more'] as num).toInt() : null;
                  final chipIn = p['chip_in'] == true;
                  final holds = p['holds'] == true;
                  // Their chip-in arrived after the last seat went.
                  final paidNoRoom = p['paid'] == true && more == null;
                  final raise = (chipIn || approvalGate ? fullFor(1 + plus) : full) && more == null;
                  final quiet = TextButton.styleFrom(foregroundColor: eventPanelInk(t, house: context.house), shape: const StadiumBorder());
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                more != null
                                    ? '$name wants to bring ${more == 1 ? '1 more' : '$more more'}'
                                    : '$name${plus > 0 ? ' +$plus' : ''} · ${p['status'] == 'maybe' ? 'maybe' : 'going'}',
                                style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: ink),
                              ),
                              if (more != null)
                                Text(
                                  plus > 0 ? "You let them in with +$plus" : 'You let them in on their own',
                                  style: TextStyle(fontSize: MimiType.caption, color: muted),
                                ),
                              if (chipIn)
                                Text(
                                  'Waiting on their ${chipFor(1 + plus)}',
                                  style: TextStyle(fontSize: MimiType.caption, color: muted),
                                )
                              else if (holds)
                                // Approval decides who comes; the money is a
                                // tick beside it, in either order.
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text('${chipFor(1 + plus)} not in yet · ', style: TextStyle(fontSize: MimiType.caption, color: muted)),
                                    InkWell(
                                      onTap: busy || key.isEmpty ? null : () => _arrived(key),
                                      child: Text(
                                        'Mark paid',
                                        style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: eventPanelInk(t, house: context.house)),
                                      ),
                                    ),
                                  ],
                                ),
                              if (paidNoRoom)
                                Text(
                                  full && !approvalGate ? 'Paid – the event filled first' : 'Paid',
                                  style: TextStyle(fontSize: MimiType.caption, color: muted),
                                ),
                              if (note.isNotEmpty)
                                Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: MimiType.caption, color: muted)),
                            ],
                          ),
                        ),
                        // A quiet choice, and the row's one main action.
                        if (more != null)
                          TextButton(
                            style: quiet,
                            onPressed: busy || key.isEmpty ? null : () => _decide(key, 'decline'),
                            child: Text(plus > 0 ? 'Keep +$plus' : 'Just $name', overflow: TextOverflow.ellipsis),
                          )
                        else
                          // UX-AUDIT-5 M6: turning someone down is quiet unless
                          // the host chooses to tell them – their choice, one tap
                          // either way, in the words under "Who can get in".
                          PopupMenuButton<bool>(
                            tooltip: 'Not now',
                            enabled: !busy && key.isNotEmpty,
                            position: PopupMenuPosition.under,
                            onSelected: (tell) => _decide(key, 'decline', tell: tell),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: false, child: Text('Turn down quietly')),
                              PopupMenuItem(value: true, child: Text('Turn down and tell them')),
                            ],
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              child: Text('Not now', style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: eventPanelInk(t, house: context.house))),
                            ),
                          ),
                        FilledButton(
                          style: _panelPrimaryStyle(t, height: 36).copyWith(
                            textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800)),
                          ),
                          onPressed: busy || key.isEmpty
                              ? null
                              : () => raise
                                  ? openFactInSettings(widget.svc)(context, 'capacity')
                                  : chipIn
                                      ? _arrived(key)
                                      : _decide(key, 'approve'),
                          child: Text(raise ? 'Raise spots' : chipIn ? 'It arrived' : (more != null ? 'Let them in' : 'Approve')),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
              ],
            ),
        ],
      ),
    );
  }
}
