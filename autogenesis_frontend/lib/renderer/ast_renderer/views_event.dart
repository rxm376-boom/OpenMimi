part of '../ast_renderer.dart';

// Private widgets behind the event primitives: waitlist, date poll, next up, join card, RSVP.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

/// The Waitlist component's chrome. Visitors see a join card (or their live
/// position + Leave once joined); the owner sees the numbered list in
/// joining order with a Done per row. Joining fires [onJoin] (the reserved
/// __waitlist_join__ intent); rows arrive back through normal state sync.
class _WaitlistView extends StatefulWidget {
  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final String noteLabel;
  final String ctaLabel;
  final List<Map<String, dynamic>> entries;
  final Widget? emptyWidget;
  final bool isOwner;
  final Map<String, dynamic>? mine;
  final int minePos;
  final void Function(String note) onJoin;
  final void Function(String id) onLeave;
  final void Function(String id) onRemove;

  const _WaitlistView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.noteLabel,
    required this.ctaLabel,
    required this.entries,
    required this.emptyWidget,
    required this.isOwner,
    required this.mine,
    required this.minePos,
    required this.onJoin,
    required this.onLeave,
    required this.onRemove,
  });

  @override
  State<_WaitlistView> createState() => _WaitlistViewState();
}

class _WaitlistViewState extends State<_WaitlistView> {
  final TextEditingController _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _join() {
    widget.onJoin(_note.text.trim());
    _note.clear();
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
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
              Icon(Icons.schedule, size: 18, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: widget.titleEdit?.call(widget.title.isEmpty ? 'Waitlist' : widget.title, tok.headingStyle('h3')) ??
                    Text(
                      widget.title.isEmpty ? 'Waitlist' : widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tok.headingStyle('h3'),
                    ),
              ),
              Text(
                widget.entries.isEmpty
                    ? ''
                    : '${widget.entries.length} waiting',
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
          if (widget.isOwner)
            ..._ownerList(tok)
          else
            _visitorCard(tok),
        ],
      ),
    );
  }

  // Owner: the numbered list in joining order — work it top-down.
  List<Widget> _ownerList(DesignTokens tok) {
    if (widget.entries.isEmpty) {
      return [
        widget.emptyWidget ??
            Padding(
              padding: tok.pad('normal'),
              child: Center(
                child: Text(
                  'Nobody is waiting right now.',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ),
            ),
      ];
    }
    return [
      for (var i = 0; i < widget.entries.length; i++)
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('tight')),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${i + 1}.',
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: tok.textMuted,
                ),
              ),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${widget.entries[i]['name'] ?? 'Guest'}',
                          style: tok.bodyStyle('sm', weight: 'semibold'),
                        ),
                        SizedBox(width: tok.space('tight')),
                        Text(
                          _relTimeCompact(widget.entries[i]['created_at']),
                          style: tok.bodyStyle('xs', color: tok.textMuted),
                        ),
                      ],
                    ),
                    if ('${widget.entries[i]['note'] ?? ''}'.isNotEmpty)
                      Text(
                        '${widget.entries[i]['note']}',
                        style: tok.bodyStyle('xs', color: tok.textMuted),
                      ),
                  ],
                ),
              ),
              if (widget.entries[i]['id'] != null)
                TextButton(
                  onPressed: () => widget.onRemove('${widget.entries[i]['id']}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('Done'),
                ),
            ],
          ),
        ),
    ];
  }

  // Visitor: their live position once joined, else the join card.
  Widget _visitorCard(DesignTokens tok) {
    final mine = widget.mine;
    if (mine != null) {
      return Container(
        width: double.infinity,
        padding: tok.pad('snug'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('card'),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    "You're #${widget.minePos} in line",
                    style: tok.bodyStyle('sm', weight: 'semibold'),
                  ),
                  Text(
                    'Joined ${_relTimeCompact(mine['created_at'])}',
                    style: tok.bodyStyle('xs', color: tok.textMuted),
                  ),
                ],
              ),
            ),
            if (mine['id'] != null)
              TextButton(
                onPressed: () => widget.onLeave('${mine['id']}'),
                child: const Text('Leave'),
              ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.noteLabel.isNotEmpty) ...[
          TextField(
            controller: _note,
            maxLength: 200,
            style: tok.bodyStyle('sm'),
            decoration: InputDecoration(
              hintText: widget.noteLabel,
              counterText: '',
              filled: true,
              fillColor: tok.surfaceInset,
              border: OutlineInputBorder(borderRadius: tok.brFor('card')),
              isDense: true,
            ),
          ),
          SizedBox(height: tok.space('tight')),
        ],
        FilledButton(
          onPressed: _join,
          child: Text(
            widget.ctaLabel.isEmpty ? 'Join the waitlist' : widget.ctaLabel,
          ),
        ),
      ],
    );
  }
}

/// The DatePoll component's chrome: candidate dates as tappable vote rows
/// (count + voter names, the viewer's own vote highlighted), plus the
/// owner-only "Lock in" per row. Votes and lock-in fire the reserved
/// __date_poll_*__ intents; everything else arrives via normal state sync.
class _DatePollView extends StatelessWidget {
  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final List<String> candidates;
  final Map<String, int> countByDate;
  final Map<String, List<String>> namesByDate;
  final Map<String, bool> mineByDate;

  /// CROSS-EVENT AVAILABILITY: candidate day -> the viewer's own event that
  /// day. Theirs alone; nobody sees anybody else's.
  final Map<String, String> busyByDate;

  final bool isOwner;
  final void Function(String date, bool on) onToggle;
  final void Function(String date) onLock;

  /// COMPONENT-CONTRACT-PLAN §5: the vote's look – list (the default),
  /// calendar, poster or compact – and the host's blocks in its three slots.
  /// Every look draws the same days, votes and lock-in; only the frame moves.
  final String preset;
  final List<Widget> header;
  final List<Widget> aside;
  final List<Widget> footer;

  const _DatePollView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.candidates,
    required this.countByDate,
    required this.namesByDate,
    required this.mineByDate,
    this.busyByDate = const {},
    required this.isOwner,
    required this.onToggle,
    required this.onLock,
    this.preset = 'list',
    this.header = const [],
    this.aside = const [],
    this.footer = const [],
  });

  static const _dows = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _label(String iso) => labelFor(iso);

  /// The server's ceiling on a span (`Build.max_span_days/0`). A range over it
  /// is refused at vote and at lock-in, so it is not drawn as a choice.
  static const maxSpanDays = 62;

  /// MULTIDAY-PLAN §5 — one candidate: an ISO day, or an ISO "first/last"
  /// range (the group picking a weekend). null for anything else, which the
  /// poll then skips, exactly as it always skipped an unreadable day.
  static ({DateTime first, DateTime? last})? parseOption(String s) {
    final parts = s.trim().split('/');
    if (parts.length == 1) {
      final d = _day(parts[0]);
      return d == null ? null : (first: d, last: null);
    }
    if (parts.length != 2) return null;
    final a = _day(parts[0]);
    final b = _day(parts[1]);
    if (a == null || b == null) return null;
    final span = b.difference(a).inDays + 1;
    if (span < 2 || span > maxSpanDays) return null;
    return (first: a, last: b);
  }

  // A calendar day on UTC, so a daylight-saving change inside a range can
  // never shave a day off its length.
  static DateTime? _day(String s) {
    final d = DateTime.tryParse(s.trim());
    return d == null ? null : DateTime.utc(d.year, d.month, d.day);
  }

  /// Every day a candidate covers – one for a day, all of them for a range.
  static List<DateTime> daysOf(String option) {
    final o = parseOption(option);
    if (o == null) return const [];
    final last = o.last ?? o.first;
    return [
      for (var d = o.first; !d.isAfter(last); d = d.add(const Duration(days: 1))) d,
    ];
  }

  /// "Fri · Oct 3" for a day; a range reads the same way with both ends –
  /// "Fri – Sun · Oct 3 – 5", or "Fri – Sun · Oct 30 – Nov 1" across months.
  static String labelFor(String option) {
    final o = parseOption(option);
    if (o == null) return option;
    final a = o.first;
    final b = o.last;
    if (b == null) return '${_dows[a.weekday - 1]} · ${_months[a.month - 1]} ${a.day}';
    final dows = '${_dows[a.weekday - 1]} – ${_dows[b.weekday - 1]}';
    final dates = a.month == b.month && a.year == b.year
        ? '${_months[a.month - 1]} ${a.day} – ${b.day}'
        : '${_months[a.month - 1]} ${a.day} – ${_months[b.month - 1]} ${b.day}';
    return '$dows · $dates';
  }

  @override
  Widget build(BuildContext context) {
    // The leader's count, so the front-running date reads at a glance.
    var top = 0;
    for (final c in candidates) {
      final n = countByDate[c] ?? 0;
      if (n > top) top = n;
    }
    final poster = preset == 'poster';
    final compact = preset == 'compact';
    final question = title.isEmpty ? 'Which day works?' : title;
    bool leads(String date) => top > 0 && (countByDate[date] ?? 0) == top;

    final heading = poster
        // THE POSTER: the question large and centred, the day in the lead
        // called out under it in the event's colour.
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              titleEdit?.call(question, tok.headingStyle('h2')) ??
                  Text(question, textAlign: TextAlign.center, maxLines: 3, style: tok.headingStyle('h2')),
              if (top > 0) ...[
                SizedBox(height: tok.space('xtight')),
                Text(
                  '${_label(candidates.firstWhere(leads))} leads with $top',
                  textAlign: TextAlign.center,
                  style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk),
                ),
              ],
            ],
          )
        : Row(
            children: [
              Icon(Icons.event_available, size: compact ? 16 : 18, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: titleEdit?.call(question, compact ? tok.bodyStyle('md', weight: 'semibold') : tok.headingStyle('h3')) ??
                    Text(
                      question,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? tok.bodyStyle('md', weight: 'semibold') : tok.headingStyle('h3'),
                    ),
              ),
            ],
          );

    final days = preset == 'calendar'
        // THE CALENDAR: each day a tile, the date large, side by side.
        ? Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('tight'),
            children: [for (final date in candidates) _tile(date, leader: leads(date))],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final date in candidates) ...[
                _row(context, date, leader: leads(date), tight: compact),
                SizedBox(height: tok.space(compact ? 'xtight' : 'tight')),
              ],
            ],
          );

    final hint = Text(
      // A poll offering weekends is not offering days.
      candidates.any((c) => c.contains('/'))
          ? 'Tap to vote – you can pick more than one.'
          : 'Tap a day to vote – you can pick more than one.',
      textAlign: poster ? TextAlign.center : TextAlign.start,
      style: tok.bodyStyle('xs', color: tok.textMuted),
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ..._partSlotBlocks(tok, header, center: poster),
        heading,
        SizedBox(height: tok.space('snug')),
        _partAside(tok, days, aside),
        if (preset == 'calendar') SizedBox(height: tok.space('tight')),
        hint,
        ..._partSlotBlocks(tok, footer, center: poster),
      ],
    );

    // THE COMPACT LOOK sits inside a section that has its own heading, so it
    // brings no card of its own.
    if (compact) return body;
    return Container(
      padding: tok.pad(poster ? 'loose' : 'relaxed'),
      decoration: BoxDecoration(
        color: poster ? tok.toneSoft('accent') : tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: poster ? tok.accent : tok.border, width: poster ? 1.5 : 1),
      ),
      child: body,
    );
  }

  /// One day as a calendar tile: the month, the date large, the weekday, and
  /// the count – the same tap to vote and the same host lock-in as a row.
  Widget _tile(String date, {required bool leader}) {
    final mine = mineByDate[date] == true;
    final busy = busyByDate[date];
    final count = countByDate[date] ?? 0;
    final o = parseOption(date);
    final first = o?.first;
    final last = o?.last;
    return SizedBox(
      width: 96,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: tok.brFor('control'),
            onTap: () => onToggle(date, !mine),
            child: Container(
              width: 96,
              padding: EdgeInsets.symmetric(vertical: tok.space('snug'), horizontal: tok.space('xtight')),
              decoration: BoxDecoration(
                color: mine ? tok.toneSoft('accent') : tok.surfaceInset,
                borderRadius: tok.brFor('control'),
                border: Border.all(color: mine ? tok.accent : (leader ? tok.accent : tok.border), width: leader ? 1.5 : 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (first != null) ...[
                    Text(_months[first.month - 1].toUpperCase(), style: tok.bodyStyle('xs', weight: 'semibold', color: tok.accentInk)),
                    Text(
                      last == null ? '${first.day}' : '${first.day}–${last.day}',
                      maxLines: 1,
                      style: tok.statValueStyle(size: last == null ? 28 : 22, color: busy != null && !mine ? tok.textMuted : null),
                    ),
                    Text(
                      last == null ? _dows[first.weekday - 1] : '${_dows[first.weekday - 1]} – ${_dows[last.weekday - 1]}',
                      maxLines: 1,
                      style: tok.bodyStyle('xs', color: tok.textMuted),
                    ),
                  ] else
                    Text(_label(date), textAlign: TextAlign.center, style: tok.bodyStyle('sm', weight: 'semibold')),
                  SizedBox(height: tok.space('xtight')),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(mine ? Icons.check_circle : Icons.radio_button_unchecked, size: 14, color: mine ? tok.accentInk : tok.textMuted),
                      const SizedBox(width: 4),
                      Text(
                        count == 0 ? '–' : '$count',
                        style: tok.bodyStyle('sm', weight: leader && count > 0 ? 'bold' : 'regular', color: leader && count > 0 ? tok.accentInk : tok.textMuted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (busy != null)
            Text(
              "You're at ${busy.isEmpty ? 'another event' : busy}",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('xs', color: tok.textFaint),
            ),
          if (isOwner)
            TextButton(
              onPressed: () => onLock(date),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('Lock in'),
            ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String date, {required bool leader, bool tight = false}) {
    final mine = mineByDate[date] == true;
    final busy = busyByDate[date];
    final count = countByDate[date] ?? 0;
    final names = namesByDate[date] ?? const <String>[];
    final preview = names.take(3).join(', ') +
        (names.length > 3 ? ' +${names.length - 3}' : '');

    return InkWell(
      borderRadius: tok.brFor('control'),
      onTap: () => onToggle(date, !mine),
      child: Container(
        padding: tok.pad(tight ? 'tight' : 'snug'),
        decoration: BoxDecoration(
          color: mine ? tok.toneSoft('accent') : tok.surfaceInset,
          borderRadius: tok.brFor('control'),
          border: Border.all(color: mine ? tok.accent : tok.border),
        ),
        // RENDER-PLAN part 2: the host's "Lock in" drops under the row when a
        // narrow device at a large text size cannot hold it beside the words
        // – a weekend's label is twice a day's, and at 3.1x the button alone
        // is most of a 320px card. A guest's row has only the count beside it.
        child: isOwner
            ? _besideOrUnder(
                tok,
                lead: _rowLine(date, mine: mine, busy: busy, count: count, preview: preview, leader: leader),
                trailing: [
                  TextButton(
                    onPressed: () => onLock(date),
                    child: const Text('Lock in'),
                  ),
                ],
              )
            : _rowLine(date, mine: mine, busy: busy, count: count, preview: preview, leader: leader),
      ),
    );
  }

  Widget _rowLine(
    String date, {
    required bool mine,
    required String? busy,
    required int count,
    required String preview,
    required bool leader,
  }) {
    return Row(
      children: [
        Icon(
          mine ? Icons.check_circle : Icons.radio_button_unchecked,
          size: 18,
          color: mine ? tok.accentInk : tok.textMuted,
        ),
        SizedBox(width: tok.space('tight')),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _label(date),
                style: busy != null && !mine
                    ? tok.bodyStyle('sm', weight: 'semibold', color: tok.textMuted)
                    : tok.bodyStyle('sm', weight: 'semibold'),
              ),
              // GREYED, AND STILL TAPPABLE — the row keeps its vote. This
              // says what the viewer has on, not what they may choose.
              if (busy != null)
                Text(
                  "You're at ${busy.isEmpty ? 'another event' : busy}",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('xs', color: tok.textFaint),
                ),
              if (preview.isNotEmpty)
                Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
            ],
          ),
        ),
        SizedBox(width: tok.space('tight')),
        Text(
          count == 0 ? '–' : '$count',
          style: tok.bodyStyle(
            'sm',
            weight: leader && count > 0 ? 'bold' : 'regular',
            color: leader && count > 0 ? tok.accentInk : tok.textMuted,
          ),
        ),
      ],
    );
  }
}

/// One place on a PlaceVote, as the renderer read it off the rows.
class _PlaceOption {
  final String id;
  final String place;
  final String address;
  final int votes;
  final List<String> names;

  /// The viewer put this one up.
  final bool mine;

  const _PlaceOption({
    required this.id,
    required this.place,
    required this.address,
    required this.votes,
    required this.names,
    required this.mine,
  });
}

/// THE PLACE VOTE'S CHROME (owner, Sep 25 2026) – the place's DatePoll: the
/// question, a place search to put somewhere up, and the places as rows with
/// their counts and who picked them (the viewer's own pick highlighted). One
/// pick each: tapping another place moves it, tapping yours takes it back.
/// The host gets "Lock in" on every row; whoever put a place up (or a host)
/// can take it off. Every tap fires a reserved __place_vote_*__ intent.
class _PlaceVoteView extends StatelessWidget {
  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final List<_PlaceOption> options;
  final String? myVote;
  final bool isHost;
  final Widget? emptyWidget;
  final Widget? suggestField;
  final void Function(String id, bool on) onVote;
  final void Function(String id) onRemove;
  final void Function(String id, String place) onLock;

  /// The date vote's looks (owner, Sep 25 2026) – list (the default), cards,
  /// poster or compact – and the host's blocks in its three slots. Every look
  /// draws the same places, votes, suggestions and lock-in; only the frame
  /// moves, exactly as on `_DatePollView`.
  final String preset;
  final List<Widget> header;
  final List<Widget> aside;
  final List<Widget> footer;

  const _PlaceVoteView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.options,
    required this.myVote,
    required this.isHost,
    required this.emptyWidget,
    required this.suggestField,
    required this.onVote,
    required this.onRemove,
    required this.onLock,
    this.preset = 'list',
    this.header = const [],
    this.aside = const [],
    this.footer = const [],
  });

  @override
  Widget build(BuildContext context) {
    final top = options.isEmpty ? 0 : options.first.votes;
    final poster = preset == 'poster';
    final compact = preset == 'compact';
    final question = title.isEmpty ? 'Where should we go?' : title;
    bool leads(_PlaceOption o) => top > 0 && o.votes == top;

    final heading = poster
        // THE POSTER: the question large and centred, the place in the lead
        // called out under it in the event's colour.
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              titleEdit?.call(question, tok.headingStyle('h2')) ??
                  Text(question, textAlign: TextAlign.center, maxLines: 3, style: tok.headingStyle('h2')),
              if (top > 0) ...[
                SizedBox(height: tok.space('xtight')),
                Text(
                  '${options.first.place} leads with $top',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk),
                ),
              ],
            ],
          )
        : Row(
            children: [
              Icon(Icons.place_outlined, size: compact ? 16 : 18, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: titleEdit?.call(question, compact ? tok.bodyStyle('md', weight: 'semibold') : tok.headingStyle('h3')) ??
                    Text(
                      question,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? tok.bodyStyle('md', weight: 'semibold') : tok.headingStyle('h3'),
                    ),
              ),
            ],
          );

    final Widget places;
    if (options.isEmpty) {
      places = emptyWidget ?? Text('Nowhere on the list yet.', style: tok.bodyStyle('sm', color: tok.textMuted));
    } else if (preset == 'cards') {
      // THE CARDS: each place a tile, its name large, side by side – as many
      // to a row as fit at this width and text size, and one full-width tile
      // a row on a narrow device (a place's name is longer than a date).
      places = LayoutBuilder(
        builder: (context, c) {
          final gap = tok.space('tight');
          final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
          final w = c.maxWidth.isFinite ? c.maxWidth : 296.0;
          final cols = ((w + gap) / (128 * scale + gap)).floor().clamp(1, 4);
          final tile = (w - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [for (final o in options) _tile(o, leader: leads(o), width: tile)],
          );
        },
      );
    } else {
      places = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final o in options) ...[
            _row(o, leader: leads(o), tight: compact),
            SizedBox(height: tok.space(compact ? 'xtight' : 'tight')),
          ],
        ],
      );
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ..._partSlotBlocks(tok, header, center: poster),
        heading,
        if (suggestField != null) ...[
          SizedBox(height: tok.space('snug')),
          suggestField!,
        ],
        SizedBox(height: tok.space('snug')),
        _partAside(tok, places, aside),
        if (options.isNotEmpty) ...[
          if (preset == 'cards') SizedBox(height: tok.space('tight')),
          Text(
            'Tap a place to vote – one pick each, and you can change it.',
            textAlign: poster ? TextAlign.center : TextAlign.start,
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
        ],
        ..._partSlotBlocks(tok, footer, center: poster),
      ],
    );

    // THE COMPACT LOOK sits inside a section that has its own heading, so it
    // brings no card of its own.
    if (compact) return body;
    return Container(
      padding: tok.pad(poster ? 'loose' : 'relaxed'),
      decoration: BoxDecoration(
        color: poster ? tok.toneSoft('accent') : tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: poster ? tok.accent : tok.border, width: poster ? 1.5 : 1),
      ),
      child: body,
    );
  }

  /// One place as a tile: the name large, the street under it, the count –
  /// the same tap to vote, the same lock-in and take-off as a row.
  Widget _tile(_PlaceOption o, {required bool leader, required double width}) {
    final picked = myVote == o.id;
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            selected: picked,
            child: InkWell(
              borderRadius: tok.brFor('control'),
              onTap: () => onVote(o.id, !picked),
              child: Container(
                width: width,
                padding: EdgeInsets.symmetric(vertical: tok.space('snug'), horizontal: tok.space('tight')),
                decoration: BoxDecoration(
                  color: picked ? tok.toneSoft('accent') : tok.surfaceInset,
                  borderRadius: tok.brFor('control'),
                  border: Border.all(color: picked || leader ? tok.accent : tok.border, width: leader ? 1.5 : 1),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.place_outlined, size: 18, color: tok.accentInk),
                    SizedBox(height: tok.space('xtight')),
                    Text(
                      o.place,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle('md', weight: 'semibold'),
                    ),
                    if (o.address.isNotEmpty && o.address != o.place)
                      Text(
                        o.address,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tok.bodyStyle('xs', color: tok.textMuted),
                      ),
                    SizedBox(height: tok.space('xtight')),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked, size: 14, color: picked ? tok.accentInk : tok.textMuted),
                        const SizedBox(width: 4),
                        Text(
                          o.votes == 0 ? '–' : '${o.votes}',
                          style: tok.bodyStyle('sm', weight: leader ? 'bold' : 'regular', color: leader ? tok.accentInk : tok.textMuted),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (isHost || o.mine)
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                if (isHost)
                  TextButton(
                    onPressed: () => onLock(o.id, o.place),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Lock in'),
                  ),
                IconButton(
                  tooltip: 'Take it off the list',
                  onPressed: () => onRemove(o.id),
                  icon: Icon(Icons.close, size: 16, color: tok.textMuted),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _row(_PlaceOption o, {required bool leader, bool tight = false}) {
    final picked = myVote == o.id;
    final preview = o.names.take(3).join(', ') + (o.names.length > 3 ? ' +${o.names.length - 3}' : '');
    final controls = <Widget>[
      if (isHost) TextButton(onPressed: () => onLock(o.id, o.place), child: const Text('Lock in')),
      if (isHost || o.mine)
        IconButton(
          tooltip: 'Take it off the list',
          onPressed: () => onRemove(o.id),
          icon: Icon(Icons.close, size: 18, color: tok.textMuted),
          visualDensity: VisualDensity.compact,
        ),
    ];
    final line = Row(
      children: [
        Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked, size: 18, color: picked ? tok.accentInk : tok.textMuted),
        SizedBox(width: tok.space('tight')),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(o.place, style: tok.bodyStyle('sm', weight: 'semibold')),
              if (o.address.isNotEmpty && o.address != o.place)
                Text(o.address, maxLines: 1, overflow: TextOverflow.ellipsis, style: tok.bodyStyle('xs', color: tok.textMuted)),
              if (preview.isNotEmpty)
                Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: tok.bodyStyle('xs', color: tok.textMuted)),
            ],
          ),
        ),
        SizedBox(width: tok.space('tight')),
        Text(
          o.votes == 0 ? '–' : '${o.votes}',
          style: tok.bodyStyle('sm', weight: leader ? 'bold' : 'regular', color: leader ? tok.accentInk : tok.textMuted),
        ),
      ],
    );
    return Semantics(
      button: true,
      selected: picked,
      child: InkWell(
        borderRadius: tok.brFor('control'),
        onTap: () => onVote(o.id, !picked),
        child: Container(
          padding: tok.pad(tight ? 'tight' : 'snug'),
          decoration: BoxDecoration(
            color: picked ? tok.toneSoft('accent') : tok.surfaceInset,
            borderRadius: tok.brFor('control'),
            border: Border.all(color: picked ? tok.accent : tok.border),
          ),
          child: controls.isEmpty ? line : _besideOrUnder(tok, lead: line, trailing: controls),
        ),
      ),
    );
  }
}

// RENDER-PLAN part 2 — WORDS TAKE THE ROOM, CONTROLS BESIDE OR UNDER.
//
// A line of words with a button (or badge) after it was a Row: the button
// kept its natural width and the words got what was left. At iOS's largest
// text (3.1x) a button alone is wider than a phone's card, so the words got
// less than nothing and the row painted the overflow stripe. Below the
// desk's own threshold — 280px at 1x, scaled with the text — the controls
// drop under the words, right-aligned; everywhere else the row reads exactly
// as it did. A Wrap would not do: it gives a long sentence its own line at
// EVERY size. LayoutBuilder is safe because every caller is a platform-drawn
// row, never under an intrinsic query; under an unbounded width (which
// cannot stack meaningfully) it is a min-size Row with a loose lead.
/// UX-AUDIT-8 L2 — WHAT ELSE THIS VIEWER HAS ON, ON ONE DAY.
///
/// `Autogenesis.Availability` exists to stop exactly one thing: "somebody
/// marks Thursday on a book club's grid having already said yes to a party
/// that Thursday, and nothing anywhere notices – the one thing a person's own
/// calendar is FOR is the one thing the calendar could not tell them".
///
/// `\$commitments` is mounted per socket and holds only the VIEWER's own
/// events, so there is no permission test here: nobody is ever handed anybody
/// else's diary to render.
///
/// A dated commitment matches outright; a repeating one carries a weekday
/// instead, and a standing Thursday collides with a specific Thursday just as
/// surely. ONE definition, because the DatePoll and the RSVP card must not be
/// able to disagree about the same evening – which is what having two copies
/// of a rule always ends in.
///
/// Returns the clashing event's title, or null. Never a refusal: people
/// double-book on purpose, and an instrument that blocked the tap would be
/// asserting something about their evening it cannot know.
const _dowTokens = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

String? commitmentOn(Map<String, dynamic> state, DateTime day) {
  for (final c in StateResolver.resolveList(r'$commitments', state)) {
    if (c is! Map) continue;
    final on = '${c['date'] ?? ''}';
    final dow = '${c['dow'] ?? ''}'.toLowerCase();
    final onDay = on.length >= 10 ? DateTime.tryParse(on.substring(0, 10)) : null;
    final sameDay = onDay != null && day.year == onDay.year && day.month == onDay.month && day.day == onDay.day;

    // The weekday counts only when there is no date: the server sends a dated
    // commitment's weekday too, and a one-off Thursday is not every Thursday.
    final sameWeekday = onDay == null && dow.isNotEmpty && _dowTokens[day.weekday - 1] == dow;
    if (sameDay || sameWeekday) {
      final why = '${c['title'] ?? ''}';
      return why.isEmpty ? null : why;
    }
  }
  return null;
}

/// COMPONENT-CONTRACT-PLAN §5 – a part's slot, drawn as the host placed it.
/// Nothing at all when the slot is empty, so a part with no slots looks
/// exactly as it did. (The RSVP keeps its own copy of the same two rules.)
List<Widget> _partSlotBlocks(DesignTokens tok, List<Widget> blocks, {bool center = false}) {
  if (blocks.isEmpty) return const [];
  final pad = EdgeInsets.symmetric(vertical: tok.space('xtight'));
  return [
    for (final b in blocks)
      Padding(
        padding: pad,
        child: center ? Align(alignment: Alignment.topCenter, child: b) : b,
      ),
  ];
}

/// A part's aside slot: beside the part's core where there is room, under it
/// where there is not.
Widget _partAside(DesignTokens tok, Widget core, List<Widget> aside) {
  if (aside.isEmpty) return core;
  final gap = tok.space('snug');
  final side = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: aside,
  );
  return LayoutBuilder(
    builder: (context, c) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      if (c.maxWidth.isFinite && c.maxWidth >= 520 * scale) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(flex: 3, child: core),
            SizedBox(width: gap),
            Expanded(flex: 2, child: side),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [core, SizedBox(height: gap), side],
      );
    },
  );
}

Widget _besideOrUnder(DesignTokens tok, {required Widget lead, required List<Widget> trailing}) {
  if (trailing.isEmpty) return lead;
  return Builder(
    builder: (context) => _BesideOrUnder(
      gap: tok.space('tight'),
      // The lead keeps a real reading width beside the buttons, or the buttons
      // go under it.
      minLead: 160 * MediaQuery.textScalerOf(context).scale(1),
      children: [lead, ...trailing],
    ),
  );
}

/// A line with its buttons beside it – or, when the buttons would leave the
/// line too narrow to read, the line full width and the buttons under it,
/// at the end.
///
/// F62 (Journey 59): this was a LayoutBuilder that went side by side at any
/// width of 280 or more, never asking how wide the buttons were. A series'
/// host footer – "Meeting 2 · resets when the host starts the next one ·
/// past meetings" beside Start next meeting and Change – got what the two
/// buttons left on a 390 device and broke into syllables. The buttons are
/// laid out first, at their own width, and the line is offered the rest.
/// Real layout only – no intrinsics, so a LayoutBuilder anywhere inside
/// is safe (see `_EqualHeightRow`).
class _BesideOrUnder extends MultiChildRenderObjectWidget {
  const _BesideOrUnder({required this.gap, required this.minLead, required super.children});

  final double gap;
  final double minLead;

  @override
  _RenderBesideOrUnder createRenderObject(BuildContext context) => _RenderBesideOrUnder(gap: gap, minLead: minLead);

  @override
  void updateRenderObject(BuildContext context, _RenderBesideOrUnder ro) {
    ro
      ..gap = gap
      ..minLead = minLead;
  }
}

class _BesideOrUnderParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderBesideOrUnder extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BesideOrUnderParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BesideOrUnderParentData> {
  _RenderBesideOrUnder({required double gap, required double minLead})
      : _gap = gap,
        _minLead = minLead;

  double _gap;
  set gap(double v) {
    if (_gap != v) {
      _gap = v;
      markNeedsLayout();
    }
  }

  double _minLead;
  set minLead(double v) {
    if (_minLead != v) {
      _minLead = v;
      markNeedsLayout();
    }
  }

  /// Whether the last layout put the buttons beside the line (for tests).
  bool beside = true;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BesideOrUnderParentData) child.parentData = _BesideOrUnderParentData();
  }

  // Never queries children (a LayoutBuilder child would throw); nothing that
  // holds this asks for a dry size.
  @override
  Size computeDryLayout(BoxConstraints constraints) => Size(constraints.hasBoundedWidth ? constraints.maxWidth : 0, 0);

  @override
  void performLayout() {
    final lead = firstChild!;
    final trailing = <RenderBox>[];
    for (var c = childAfter(lead); c != null; c = childAfter(c)) {
      trailing.add(c);
    }
    final bounded = constraints.hasBoundedWidth;
    final maxW = bounded ? constraints.maxWidth : double.infinity;

    // The buttons first, at their own width.
    var trailW = 0.0;
    for (final t in trailing) {
      t.layout(BoxConstraints(maxWidth: maxW), parentUsesSize: true);
      trailW += _gap + t.size.width;
    }

    final leadW = bounded ? maxW - trailW : double.infinity;
    beside = !bounded || leadW >= _minLead;

    if (beside) {
      lead.layout(bounded ? BoxConstraints.tightFor(width: leadW) : const BoxConstraints(), parentUsesSize: true);
      var h = lead.size.height;
      for (final t in trailing) {
        if (t.size.height > h) h = t.size.height;
      }
      (lead.parentData! as _BesideOrUnderParentData).offset = Offset(0, (h - lead.size.height) / 2);
      var x = lead.size.width;
      for (final t in trailing) {
        x += _gap;
        (t.parentData! as _BesideOrUnderParentData).offset = Offset(x, (h - t.size.height) / 2);
        x += t.size.width;
      }
      size = constraints.constrain(Size(x, h));
      return;
    }

    // Under: the line full width, the buttons wrapped beneath it at the end.
    lead.layout(BoxConstraints.tightFor(width: maxW), parentUsesSize: true);
    (lead.parentData! as _BesideOrUnderParentData).offset = Offset.zero;
    var y = lead.size.height + _gap;
    var i = 0;
    while (i < trailing.length) {
      // One run: as many buttons as fit.
      var runW = trailing[i].size.width;
      var runH = trailing[i].size.height;
      var j = i + 1;
      while (j < trailing.length && runW + _gap + trailing[j].size.width <= maxW) {
        runW += _gap + trailing[j].size.width;
        if (trailing[j].size.height > runH) runH = trailing[j].size.height;
        j++;
      }
      var x = maxW - runW;
      for (var k = i; k < j; k++) {
        final t = trailing[k];
        (t.parentData! as _BesideOrUnderParentData).offset = Offset(x < 0 ? 0 : x, y + (runH - t.size.height) / 2);
        x += t.size.width + _gap;
      }
      y += runH + _gap;
      i = j;
    }
    size = constraints.constrain(Size(maxW, y - _gap));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// The Rsvp component's chrome (HOST-PLAN §1): three answer buttons, a
/// plus-ones stepper + note (shown once "Going" is chosen), the live counts,
/// who's going, and — for hosts — close/reopen plus "answer for someone"
/// on the not-responded rows. Every write goes through the reserved
/// __rsvp_*__ intents; the payload arrives back through normal sync.
/// The NextUp block (ROUNDS-PLAN §1). A date spine — the day number large,
/// the month and weekday beside it — with the time/place line, the cadence
/// chip, a "moved" hint when the host shifted this one, the countdown, an
/// optional bound note (this round's prompt), and the round line for a page
/// that declares epochs. Hosts get "Set the next one" and "Start next round".
class _NextUpView extends StatelessWidget {
  const _NextUpView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.date,
    required this.lifecycle,
    required this.cadence,
    required this.moved,
    required this.startTime,
    required this.endTime,
    required this.venue,
    required this.showCountdown,
    required this.note,
    required this.empty,
    required this.isHost,
    required this.round,
    required this.roundReset,
    required this.roundLabel,
    required this.onEdit,
    required this.onNextRound,
    required this.onHistory,
    this.endDate = '',
    this.hostClock = '',
    this.serverSpanDay = 0,
    this.dayTba = '',
    this.roundDay = '',
    this.dayBy = '',
    this.hasPast = false,
    this.preset = 'card',
    this.header = const [],
    this.aside = const [],
    this.footer = const [],
  });

  /// The record has something in it even while [round] is 1 – a called-off
  /// night takes no number.
  final bool hasPast;

  /// COMPONENT-CONTRACT-PLAN §5: the card's look – card (the default),
  /// ticket, banner or one line – and the host's blocks in its three slots.
  /// Every look says the same date, time, place, countdown and round, and
  /// keeps the host's buttons; only the frame moves.
  final String preset;
  final List<Widget> header;
  final List<Widget> aside;
  final List<Widget> footer;

  /// ROUND-DAY-PLAN: 'week' | 'month' while this round of a series whose day
  /// changes has no day yet, '' otherwise; and who gives it one.
  final String dayTba;
  final String dayBy;

  /// The open round's day by its own window – "this month's day",
  /// "November's day" (walk, Journey 16: November's round said "Set this
  /// month's day" on Oct 2). The server's projection; '' without one.
  final String roundDay;

  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final String date;

  /// MULTIDAY-PLAN §3 — `$context.event.end_date`: the last day of an event
  /// that runs several days, "" on one day.
  final String endDate;

  /// Which day of the span the SERVER says it is, counted in the EVENT's own
  /// day (`$context.event.day_number`): 0 outside the span, and 0 from a
  /// payload old enough not to carry it, where the device's own count stands
  /// in. The rail prints this number too — one reading, two surfaces.
  final int serverSpanDay;
  final String lifecycle;
  final String cadence;
  final bool moved;
  final String startTime;
  final String endTime;
  /// F13: the host's start ("6 PM in Chicago") when [startTime]/[endTime]
  /// are on the viewer's own clock; '' when they are the host's.
  final String hostClock;
  final String venue;
  final bool showCountdown;
  final String note;
  final String empty;
  final bool isHost;
  final int? round;
  final String roundReset;
  final String roundLabel;
  final VoidCallback onEdit;
  final VoidCallback onNextRound;
  final VoidCallback onHistory;

  bool get _hasPastLine => (round ?? 0) > 1 || hasPast;

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  String _clock(String hhmm) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(hhmm.trim());
    if (m == null) return hhmm;
    final h = int.parse(m.group(1)!);
    final min = m.group(2)!;
    final suffix = h >= 12 ? 'PM' : 'AM';
    var h12 = h % 12;
    if (h12 == 0) h12 = 12;
    return min == '00' ? '$h12 $suffix' : '$h12:$min $suffix';
  }

  /// "Fri, Oct 3" – the house long date the server's range words use.
  static String _longDay(DateTime d) => '${_days[d.weekday - 1]}, ${_months[d.month - 1]} ${d.day}';

  /// Whole calendar days from [a] to [b], on UTC dates so a daylight-saving
  /// change inside a span cannot shave a day off it.
  static int _dayDiff(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;

  @override
  Widget build(BuildContext context) {
    final parsed = DateTime.tryParse(date);
    final roundTba = parsed == null && (dayTba == 'week' || dayTba == 'month');
    final rd = roundDay.isNotEmpty ? roundDay : "this $dayTba's day";
    final rdCap = rd.isEmpty ? rd : '${rd[0].toUpperCase()}${rd.substring(1)}';
    final days = parsed == null ? null : Formatters.daysUntil(date, rendererNow(context));
    final heading = title.isEmpty ? (lifecycle == 'recurring' ? 'Next up' : 'When') : title;

    // MULTIDAY-PLAN §3 — AN EVENT THAT RUNS SEVERAL DAYS. The spine keeps the
    // first day; the line under the countdown says the whole range; and the
    // countdown stops counting from the first day once it has started. Day
    // two of a weekend away read "Yesterday" – the event talking about itself
    // in the past tense while everybody was at the lake.
    final last = DateTime.tryParse(endDate);
    final span = parsed != null && last != null && _dayDiff(parsed, last) > 0;
    final spanLength = span ? _dayDiff(parsed, last) + 1 : 1;
    // Counted on UTC dates like the span itself (`_dayDiff`), not through
    // `daysUntil`, which differences two LOCAL midnights and truncates: across
    // a spring-forward 47 hours read as one day, so the Sunday of a Fri–Sun
    // trip said "Day 2 of 3".
    final deviceToday = rendererNow(context);
    // The server's count when it sent one; the device's only as a fallback.
    final spanDay = !span
        ? 0
        : serverSpanDay > 0
            ? serverSpanDay
            : _dayDiff(parsed, deviceToday) + 1;
    final during = span && spanDay >= 1 && spanDay <= spanLength;
    // The spine lights on the event's day – every one of them.
    final live = span ? during : days == 0;

    final whenParts = <String>[];
    if (span) {
      whenParts.add('${_longDay(parsed)} – ${_longDay(last)}');
    }
    // The clock is the first day's start; from day two it is not when
    // anything starts.
    if (startTime.isNotEmpty && !(during && spanDay > 1)) {
      final range = endTime.isNotEmpty ? '${_clock(startTime)}–${_clock(endTime)}' : _clock(startTime);
      whenParts.add(hostClock.isEmpty ? range : '$range your time');
      if (hostClock.isNotEmpty) whenParts.add(hostClock);
    }
    if (venue.isNotEmpty) whenParts.add(venue);

    final String countdown;
    if (days == null) {
      countdown = '';
    } else if (span && days <= 0) {
      final sinceEnd = _dayDiff(last, deviceToday);
      countdown = during
          ? 'Day $spanDay of $spanLength'
          : sinceEnd == 1
              ? 'Ended yesterday'
              : 'Ended $sinceEnd days ago';
    } else {
      countdown = days == 0
          ? 'Today'
          : days == 1
              ? 'Tomorrow'
              : days > 1
                  ? 'In $days days'
                  : days == -1
                      ? 'Yesterday'
                      : '${-days} days ago';
    }

    final hostEdit = isHost
        ? TextButton.icon(
            onPressed: onEdit,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            icon: const Icon(Icons.edit_calendar_outlined, size: 16),
            label: Text(parsed == null
                ? (roundTba ? 'Set $rd' : 'Set the next one')
                : 'Change'),
          )
        : null;

    final emptyLine = roundTba
        // ROUND-DAY-PLAN: a round whose day is still to come says whose move
        // it is – the vote, or the host's announcement.
        ? (dayBy == 'guests'
            ? "Everyone's voting on $rd."
            : (isHost ? 'Set $rd and everyone hears it.' : '$rdCap is still to be announced.'))
        : empty.isNotEmpty
            ? empty
            : (isHost ? 'No date yet – set the next one so everyone can plan.' : 'The next date is still being set.');

    final headingRow = Row(
      children: [
        Icon(Icons.event_repeat, size: 18, color: tok.accentInk),
        SizedBox(width: tok.space('tight')),
        Expanded(
          child: titleEdit?.call(heading, tok.headingStyle('h3')) ??
              Text(heading, maxLines: 1, overflow: TextOverflow.ellipsis, style: tok.headingStyle('h3')),
        ),
        // Sep 26 2026: a page's own body face (every event wears one now) can
        // make the pill wider than the row at the largest text – it gives way
        // and ellipsizes rather than running off the edge.
        if (cadence.isNotEmpty)
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: tok.accentSoft, borderRadius: BorderRadius.circular(999)),
              child: Text(cadence, maxLines: 1, overflow: TextOverflow.ellipsis, style: tok.bodyStyle('xs', weight: 'semibold', color: tok.accentInk)),
            ),
          ),
      ],
    );

    final emptyRow = Row(
      children: [
        Icon(Icons.hourglass_empty, size: 16, color: tok.textMuted),
        SizedBox(width: tok.space('tight')),
        Expanded(child: Text(emptyLine, style: tok.bodyStyle('sm', color: tok.textMuted))),
      ],
    );

    // The date spine: day number large, month + weekday beside.
    Widget spineText({required Color month, required Color day, required Color dow}) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_months[parsed!.month - 1].toUpperCase(), style: tok.bodyStyle('xs', weight: 'semibold', color: month)),
            Text('${parsed.day}', style: tok.statValueStyle(color: day, size: 30)),
            Text(_days[parsed.weekday - 1], style: tok.bodyStyle('xs', color: dow)),
          ],
        );

    Widget movedLine() => Padding(
          padding: EdgeInsets.only(top: tok.space('xtight')),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.swap_horiz, size: 14, color: tok.toneInk('warning')),
              const SizedBox(width: 4),
              Text('Moved from the usual day', style: tok.bodyStyle('xs', color: tok.toneInk('warning'))),
            ],
          ),
        );

    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showCountdown && countdown.isNotEmpty)
          Text(countdown, style: tok.headingStyle('h2', color: live ? tok.accentInk : null)),
        if (whenParts.isNotEmpty) Text(whenParts.join(' · '), style: tok.bodyStyle('sm', color: tok.textMuted)),
        if (moved) movedLine(),
      ],
    );

    final noteBox = note.isEmpty
        ? null
        : Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(color: tok.surfaceAlt, borderRadius: tok.brFor('card')),
            child: Text(note, style: tok.bodyStyle('sm')),
          );

    // RENDER-PLAN part 2: on 17 event pages the host's buttons beside the
    // round line ran 52px off a phone at iOS's largest text; they drop under
    // it there.
    final hostRow = (round == null && hostEdit == null)
        ? null
        : _besideOrUnder(
            tok,
            lead: round != null
                // The round line opens "Past rounds" once there is a past.
                ? InkWell(
                    onTap: _hasPastLine ? onHistory : null,
                    child: Text(
                      '${roundLabel.isEmpty ? 'Round' : roundLabel} $round · ${roundReset == 'manual' ? 'resets when the host starts the next one' : 'resets itself the morning after'}'
                      '${_hasPastLine ? ' · past ${roundLabel.isEmpty ? 'rounds' : '${roundLabel.toLowerCase()}s'}' : ''}',
                      style: tok.bodyStyle('xs', color: _hasPastLine ? tok.accentInk : tok.textMuted),
                    ),
                  )
                : const SizedBox.shrink(),
            trailing: [
              if (round != null && isHost)
                TextButton(
                  onPressed: onNextRound,
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: Text('Start next ${roundLabel.isEmpty ? 'round' : roundLabel.toLowerCase()}'),
                ),
              if (hostEdit != null) hostEdit,
            ],
          );

    List<Widget> tail() => [
          if (noteBox != null) ...[SizedBox(height: tok.space('snug')), noteBox],
          if (hostRow != null) ...[SizedBox(height: tok.space('tight')), hostRow],
        ];

    Widget framed(Widget child, {bool onColour = false, String pad = 'relaxed'}) => Container(
          padding: tok.pad(pad),
          decoration: BoxDecoration(
            color: onColour ? tok.toneSoft('accent') : tok.surface,
            borderRadius: tok.brFor('card'),
            border: Border.all(color: onColour ? tok.accent : tok.border, width: onColour ? 1.5 : 1),
          ),
          child: child,
        );

    switch (preset) {
      // THE TICKET: the date on a stub in the event's colour, torn from the
      // details beside it.
      case 'ticket':
        final stub = Container(
          width: 84,
          padding: EdgeInsets.symmetric(vertical: tok.space('normal')),
          color: tok.accent,
          alignment: Alignment.center,
          child: parsed == null
              ? Icon(Icons.hourglass_empty, color: tok.onAccent)
              : spineText(month: tok.onAccentMuted, day: tok.onAccent, dow: tok.onAccentMuted),
        );
        final ticket = ClipRRect(
          borderRadius: tok.brFor('card'),
          child: Container(
            decoration: BoxDecoration(
              color: tok.surface,
              border: Border.all(color: tok.border),
              borderRadius: tok.brFor('card'),
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  stub,
                  // The tear: a column of small holes between stub and ticket.
                  SizedBox(
                    width: 10,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (var i = 0; i < 5; i++)
                          Container(width: 4, height: 4, decoration: BoxDecoration(color: tok.border, shape: BoxShape.circle)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: tok.pad('snug'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          headingRow,
                          SizedBox(height: tok.space('xtight')),
                          if (parsed == null) Text(emptyLine, style: tok.bodyStyle('sm', color: tok.textMuted)) else details,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ..._partSlotBlocks(tok, header),
            _partAside(tok, ticket, aside),
            ...tail(),
            ..._partSlotBlocks(tok, footer),
          ],
        );

      // THE BANNER: the countdown large and centred on the event's colour.
      case 'banner':
        Widget centred(Widget w) => Align(alignment: Alignment.topCenter, child: w);
        return framed(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ..._partSlotBlocks(tok, header, center: true),
              Text(heading.toUpperCase(), textAlign: TextAlign.center, style: tok.headingStyle('overline', color: tok.accentInk)),
              SizedBox(height: tok.space('xtight')),
              _partAside(
                tok,
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (parsed == null)
                      Text(emptyLine, textAlign: TextAlign.center, style: tok.bodyStyle('md', color: tok.textMuted))
                    else ...[
                      if (showCountdown && countdown.isNotEmpty)
                        Text(countdown, textAlign: TextAlign.center, style: tok.headingStyle('h1', color: tok.accentInk)),
                      Text(
                        span ? whenParts.join(' · ') : [_longDay(parsed), ...whenParts].join(' · '),
                        textAlign: TextAlign.center,
                        style: tok.bodyStyle('md', weight: 'semibold'),
                      ),
                      if (cadence.isNotEmpty) Text(cadence, textAlign: TextAlign.center, style: tok.bodyStyle('sm', color: tok.textMuted)),
                      if (moved) centred(movedLine()),
                    ],
                  ],
                ),
                aside,
              ),
              ...tail(),
              ..._partSlotBlocks(tok, footer, center: true),
            ],
          ),
          onColour: true,
          pad: 'loose',
        );

      // ONE LINE, no card: for a page that leads with something else.
      case 'line':
        final bits = <String>[
          heading,
          if (parsed == null) emptyLine else ...[
            if (!span) _longDay(parsed),
            ...whenParts,
            if (showCountdown && countdown.isNotEmpty) countdown,
          ],
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ..._partSlotBlocks(tok, header),
            _partAside(
              tok,
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.event_repeat, size: 16, color: tok.accentInk),
                  SizedBox(width: tok.space('tight')),
                  Expanded(child: Text(bits.join(' · '), style: tok.bodyStyle('sm', weight: 'semibold'))),
                ],
              ),
              aside,
            ),
            if (moved) movedLine(),
            if (note.isNotEmpty) ...[
              SizedBox(height: tok.space('xtight')),
              Text(note, style: tok.bodyStyle('sm', color: tok.textMuted)),
            ],
            if (hostRow != null) ...[SizedBox(height: tok.space('xtight')), hostRow],
            ..._partSlotBlocks(tok, footer),
          ],
        );
    }

    // THE CARD (the default): the date spine beside the countdown, the time
    // and the place.
    final dateRow = parsed == null
        ? emptyRow
        : Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 64,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: live ? tok.accent : tok.accentSoft,
                  borderRadius: tok.brFor('card'),
                ),
                child: spineText(
                  month: live ? tok.onAccentMuted : tok.accentInk,
                  day: live ? tok.onAccent : tok.accentInk,
                  dow: live ? tok.onAccentMuted : tok.textMuted,
                ),
              ),
              SizedBox(width: tok.space('normal')),
              Expanded(child: details),
            ],
          );
    return framed(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ..._partSlotBlocks(tok, header),
          headingRow,
          SizedBox(height: tok.space('snug')),
          _partAside(tok, dateRow, aside),
          ...tail(),
          ..._partSlotBlocks(tok, footer),
        ],
      ),
    );
  }
}

/// VIRTUAL-PLAN §M3 — the way in, drawn the same on every event.
///
/// Four states, and the reason there are four is that "there is a link" is
/// not what a guest wants to know at 19:58. It never receives the URL: the
/// tap is a callback the renderer closed over, so nothing here can print,
/// copy or leak it.
class _JoinCard extends StatefulWidget {
  final DesignTokens tok;

  /// The service's name, or '' for one the table does not know — which is a
  /// first-class case, not a fallback.
  final String platform;

  /// Why there is no link for this viewer, already in their language. Empty
  /// when they have one.
  final String lockedLine;

  /// A hybrid event has a room as well, and its card says so — half the
  /// guests are travelling and the link is not their way in.
  final bool hybrid;

  final String date;
  final String startTime;
  final String endTime;
  // UX-AUDIT-2 M2: the start as an instant (ISO UTC) when the event has a
  // clock; '' for a floating time.
  final String startsAt;
  final VoidCallback? onOpen;

  const _JoinCard({
    required this.tok,
    required this.platform,
    required this.lockedLine,
    required this.hybrid,
    required this.date,
    required this.startTime,
    required this.endTime,
    this.startsAt = '',
    required this.onOpen,
  });

  @override
  State<_JoinCard> createState() => _JoinCardState();
}

class _JoinCardState extends State<_JoinCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // "Opens in 12 minutes" is only true for a minute. A rebuild every 30s is
    // enough for a line that counts in minutes, and cheap enough not to think
    // about — the alternative is a card that says "in 12 minutes" an hour
    // after it started, which is worse than saying nothing.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// The event's start and end as local DateTimes, or nulls. Deliberately
  /// forgiving: every one of these is optional on a real event, and a card
  /// that throws on a missing end time is worse than one that says less.
  (DateTime?, DateTime?) _window() {
    final day = DateTime.tryParse(widget.date.trim());
    if (day == null) return (null, null);

    DateTime? at(String hhmm) {
      final parts = hhmm.trim().split(':');
      if (parts.length < 2) return null;
      final h = int.tryParse(parts[0]), m = int.tryParse(parts[1]);
      if (h == null || m == null) return null;
      return DateTime(day.year, day.month, day.day, h, m);
    }

    var start = at(widget.startTime);
    var end = at(widget.endTime);
    // A window that ends before it starts crossed midnight — the same reading
    // the agenda's `day_starts_at` exists for.
    if (start != null && end != null && end.isBefore(start)) {
      end = end.add(const Duration(days: 1));
    }
    // UX-AUDIT-2 M2: the host's wall time was read as the VIEWER's, so a
    // London guest of a 7 PM Chicago event saw "Happening now" six hours
    // early. With a declared clock the start is a real instant; the window
    // keeps its length.
    final instant = DateTime.tryParse(widget.startsAt);
    if (instant != null) {
      final length = (start != null && end != null) ? end.difference(start) : null;
      start = instant.toLocal();
      end = length == null ? null : start.add(length);
    }
    return (start ?? day, end);
  }

  /// not yet · opens in N · live · ended. Null means the event has no clock
  /// to measure against, and the card simply does not claim one.
  String? _stateLine() {
    final (start, end) = _window();
    if (start == null) return null;
    final now = rendererNow(context);

    final finish = end ?? start.add(const Duration(hours: 3));
    if (now.isAfter(finish)) return 'This one has finished';

    if (now.isAfter(start) || now.isAtSameMomentAs(start)) return 'Happening now';

    final until = start.difference(now);
    if (until.inMinutes <= 60) {
      final m = until.inMinutes;
      if (m <= 1) return 'Starts in a minute';
      return 'Starts in $m minutes';
    }
    if (until.inHours < 24) {
      final h = until.inHours;
      return 'Starts in $h ${h == 1 ? 'hour' : 'hours'}';
    }
    final d = until.inDays;
    return 'Starts in $d ${d == 1 ? 'day' : 'days'}';
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final locked = widget.onOpen == null;
    final line = _stateLine();
    final where = widget.platform.isEmpty ? 'Online' : 'On ${widget.platform}';

    return Container(
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
        border: Border.all(color: tok.border),
      ),
      child: Row(
        children: [
          Icon(Icons.videocam_outlined, size: 20, color: tok.textMuted),
          SizedBox(width: tok.space('tight')),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.hybrid ? '$where, or come along' : where,
                  style: tok.bodyStyle('sm', weight: 'semibold'),
                ),
                if (locked)
                  Text(widget.lockedLine, style: tok.bodyStyle('xs', color: tok.textMuted))
                else if (line != null)
                  Text(line, style: tok.bodyStyle('xs', color: tok.textMuted)),
              ],
            ),
          ),
          if (!locked) ...[
            SizedBox(width: tok.space('tight')),
            FilledButton(
              onPressed: widget.onOpen,
              child: const Text('Join'),
            ),
          ],
        ],
      ),
    );
  }
}

class _RsvpView extends StatefulWidget {
  final DesignTokens tok;
  final String title;
  /// The host's tap-in-place editor for this part's title in edit mode
  /// (`_partTitleEdit`), given the words and the style it draws them in;
  /// null everywhere else.
  final Widget Function(String text, TextStyle style)? titleEdit;
  final String noteLabel;
  final List<String> options;
  final bool showList;
  /// EVENT-PAGE-PLAN §3 – `layout: "compact"`: the answer where a guest
  /// first looks, inside the event's opening banner. The buttons, the guest's
  /// own answer and its steps stay; the title goes (the banner is the title),
  /// and the guest list and the host's lists move behind one line – "12 going
  /// · 3 maybe · See who's coming" – that opens them in a sheet. Everything a
  /// full card can do, one tap further down.
  final bool compact;
  /// COMPONENT-CONTRACT-PLAN §4 – the part's look: card | compact | poster |
  /// list. Only the frame changes; every answer, list and step is the same.
  final String preset;
  /// The part's slots: display blocks the host or Mimi put inside it – above
  /// the question, beside the answer, under the card.
  final List<Widget> header;
  final List<Widget> aside;
  final List<Widget> footer;
  final bool plusOnesAllowed;
  final int plusOnesMax;
  // TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): how many play on a team when
  // the RSVP plays in teams (2–6), else 0. A going answer is then one team –
  // its name and its teammates, named – and spots and price read per team.
  final int teamSize;
  final bool isHost;
  final bool open;
  final bool closedByHost;
  // ARCHIVE-PLAN §4.2: WHY it is closed - "cancelled" | "ended" | "over" |
  // "deadline" | "host", resolved server-side, empty while it is open. The
  // notice used to name the deadline whatever the reason, which was simply
  // false for a guest of an event that just happened and never had one.
  final String closedReason;
  final String? deadline;
  final int? capacity;
  final int? spotsLeft;
  final bool full;
  final Map<String, dynamic> counts;
  final List<Map<String, dynamic>> going;
  final List<Map<String, dynamic>> maybe;
  final List<Map<String, dynamic>> notResponded;
  // Guest privacy: answers waiting on a host (hosts only), whether this
  // viewer may see the lists at all, and the event's level (open | rsvp |
  // approval) so the lock line can say what unlocks them.
  final List<Map<String, dynamic>> pending;
  final bool listsLocked;
  final String privacy;
  /// The LIST gate in force (open | rsvp | approval | hosts), resolved
  /// server-side because NULL means "follows the address gate" and only the
  /// server knows that. Distinct from `privacy`, which is the ADDRESS gate —
  /// the locked line used to read that one and promise a guest something that
  /// would never happen.
  final String listLevel;

  /// The guest list's own reveal while it is pending (ISO, UTC), or ''.
  final String listRevealAt;
  final Map<String, dynamic>? mine;
  final Widget? emptyWidget;
  final bool hasWaitlist;
  // {collection, platform, count, mine: {id, position}?, rows: [...]}
  final Map<String, dynamic> waitlist;
  // {counts, summary, people (hosts), mine {dietary, access, note, source}, vocabulary}
  final Map<String, dynamic> needs;
  /// PHASE-PLAN §2: {asked, need, driving, seats, short, line, mine,
  /// vocabulary, seats_max}. Empty when the page doesn't ask.
  final Map<String, dynamic> transport;
  /// ASKS-PLAN §1: {asked, questions, mine, missing, counts, tally (hosts),
  /// lines (hosts), people (hosts)}. Empty when the page asks nothing.
  final Map<String, dynamic> asks;
  /// GUESTS §1: {mode, asked, required, name_max, mine, counts, line,
  /// people (hosts), owing (hosts)} — the names of the people each guest is
  /// bringing. Empty when the page doesn't ask for them.
  final Map<String, dynamic> guests;
  /// VIRTUAL-PLAN §M4: {asked, in_person, online, unsaid, headcount,
  /// answered, split, line, mine, people (hosts), vocabulary}. `asked` is
  /// true only on a HYBRID event, and unlike every sibling above it is not a
  /// page declaration — the platform's own `channel` column decides, so no
  /// page can switch the host's catering count off.
  final Map<String, dynamic> cohort;
  /// VIRTUAL-PLAN §4.2: 'tally' | 'named'. Server-derived from the guest
  /// count, declared by nothing. Between two and eight people the DATA is
  /// identical and the presentation should not be — a poker night wants
  /// "Sam's in, Jo hasn't said, Alex is out", not "2 of 5 responded".
  final String roster;
  final bool isAccount;
  final void Function(
    String status,
    int plusOnes,
    String note,
    Map<String, dynamic>? needs,
    bool remember,
    String? transport,
    int spareSeats,
    bool shareTransport,
    Map<String, dynamic>? answers,
    List<String>? guests,
    String? mode,
    List<int>? days,
    // UX-AUDIT-6 M1: the named plus-ones who left an email – `[{name, email}]`,
    // from the Going step only (null leaves them as they were).
    List<Map<String, String>>? companions,
    // TEAMS: the team's name, from the Going step of a team RSVP only.
    String? team,
  ) onAnswer;
  /// MULTIDAY-PLAN §4 — "Which days?": {asked, label, days: [{n, date, label,
  /// going, headcount}], line, mine: [n] | null, people (hosts)}. `asked` is
  /// the server's reading – the Rsvp's `days` prop on AND the event running
  /// several days – so a one-day event never draws a chip.
  final Map<String, dynamic> days;
  /// Answering the host's questions alone — no status, no seat, no approval.
  final void Function(Map<String, dynamic> answers) onAnswerQuestions;
  final void Function(String memberKey, String status) onAnswerFor;
  /// A HOST answers one of the questions FOR a guest — the deposit they took
  /// in cash, the shirt size someone texted. Distinct from onAnswerFor, which
  /// answers whether that person is coming.
  final void Function(String memberKey, Map<String, dynamic> answers)
      onAnswerQuestionsFor;
  /// A HOST numbers everyone coming who has no number yet, in the order they
  /// answered – a host-set number question (race numbers, tables).
  final void Function(String questionKey)? onNumberInOrder;
  final void Function(String memberKey, String decision) onApprove;
  /// Tap a name. The platform draws the sheet — who they are, the links they
  /// chose to publish and their public events — so nothing about a person is
  /// the page's to render.
  final void Function(String memberKey)? onOpenPerson;
  /// Close or reopen the EVENT's answers; null on a session's card (F83), whose
  /// answers that switch never governed.
  final void Function(bool open)? onToggleOpen;
  /// [party] (F95): who the guest was bringing – `{plus_ones, team,
  /// guests}` – so a place in line is the whole party's, not one seat.
  final void Function(String note, {Map<String, dynamic>? party})? onJoinWaitlist;
  /// DAYS-AND-SLOTS-PLAN §A2: wait for a spot on these FULL days (a day with
  /// its own limit, at it). Null: the page has nowhere to wait.
  final void Function(List<int> days)? onWaitForDays;
  final void Function(String id)? onLeaveWaitlist;
  /// A HOST lets this person in off the waitlist (F86, Journey 67): the
  /// platform's admission for that one person – the day they wait for, the
  /// room check and the wait cleanup – not an answer written for them.
  final void Function(String memberKey)? onAdmit;
  // CHECK-IN (Sep 17 2026): the viewer's own code, when the host turned
  // check-in on — `{on, qr, code, checked_in_at}` — and the tap that shows it.
  final Map<String, dynamic> checkIn;
  final VoidCallback? onShowCheckIn;
  // UX-AUDIT-2 H2: the viewer's own .ics, server-set when they are coming or
  // maybe coming. Drawn on their answer line for every guest, signed in or not.
  final VoidCallback? onAddToCalendar;
  // UX-AUDIT-2 M5: the viewer's own thread with the hosts (`{count,
  // host_replied}`), and the way into it.
  final Map<String, dynamic>? hostThread;
  final VoidCallback? onMessageHost;
  // UX-AUDIT-3 M6: on a series, the guest's standing yes. `everyLabel` is the
  // cadence's own word ("Every week", "Every month"); null onEvery = not offered.
  final bool every;
  final String everyLabel;
  final void Function(bool on)? onEvery;
  // UX-AUDIT-7 H3: their standing yes has gone dormant — carried for a run of
  // rounds in which they never opened the event, so the platform stopped
  // stating it for them. They are still a regular; the line asks, one tap
  // starts it again, and nothing has been removed.
  final bool everyDormant;
  // UX-AUDIT-7 M1: what it costs, formatted, for the moment they commit. The
  // price was stored, printed in the details, chased and reconciled, and the
  // one place it never appeared was the card where somebody says yes.
  final String costLine;
  // SETTINGS-PLAN §4: chip-in (null when off, or nowhere to send it), and
  // the funnel's two moments – ('shown' | 'tapped', props).
  final _ChipIn? chipIn;
  final void Function(String event, Map<String, dynamic> props)? onChipIn;
  // UX-AUDIT-4 M3: the answer a guest tapped in the invitation or chase
  // email ('going' | 'maybe' | 'no'), PICKED on arrival and never sent by
  // itself – a mail scanner opens every link, so only a tap here answers.
  // `hostName` is who "we'll let … know" names; `onPreselect` reports
  // ('shown' | 'sent' | 'dismissed', answer) back to the screen.
  final String? preselect;
  final String hostName;
  final void Function(String event, String answer)? onPreselect;
  // UX-AUDIT-5 M2: the day moved after this guest said going or maybe, and
  // they haven't answered since – the question to ask them ("Still coming on
  // Sat, Oct 12?", in the host's words). Null for everyone else.
  final String? movedQuestion;
  /// UX-AUDIT-8 L2: the title of something this viewer already has on THIS
  /// event's day, or null. Resolved at the render site through the one
  /// reader (`commitmentOn`), so the card stays presentational and the
  /// DatePoll beside it cannot answer the same question differently.
  final String? clashWith;

  const _RsvpView({
    required this.tok,
    required this.title,
    this.titleEdit,
    required this.noteLabel,
    required this.options,
    required this.showList,
    this.compact = false,
    this.preset = 'card',
    this.header = const [],
    this.aside = const [],
    this.footer = const [],
    required this.plusOnesAllowed,
    required this.plusOnesMax,
    this.teamSize = 0,
    required this.isHost,
    required this.open,
    required this.closedByHost,
    required this.closedReason,
    required this.deadline,
    required this.capacity,
    required this.spotsLeft,
    required this.full,
    required this.counts,
    required this.going,
    required this.maybe,
    required this.notResponded,
    this.pending = const [],
    this.listsLocked = false,
    this.privacy = 'open',
    this.listLevel = 'open',
    this.listRevealAt = '',
    required this.mine,
    required this.emptyWidget,
    required this.hasWaitlist,
    this.waitlist = const {},
    this.needs = const {},
    this.isAccount = false,
    this.transport = const <String, dynamic>{},
    this.asks = const <String, dynamic>{},
    this.guests = const <String, dynamic>{},
    this.cohort = const <String, dynamic>{},
    this.roster = 'tally',
    this.days = const <String, dynamic>{},
    required this.onAnswer,
    required this.onAnswerQuestions,
    required this.onAnswerFor,
    required this.onAnswerQuestionsFor,
    this.onNumberInOrder,
    required this.onApprove,
    this.onOpenPerson,
    required this.onToggleOpen,
    required this.onJoinWaitlist,
    this.onWaitForDays,
    this.onLeaveWaitlist,
    this.onAdmit,
    this.checkIn = const <String, dynamic>{},
    this.onShowCheckIn,
    this.onAddToCalendar,
    this.hostThread,
    this.onMessageHost,
    this.every = false,
    this.everyLabel = 'Every time',
    this.onEvery,
    this.everyDormant = false,
    this.costLine = '',
    this.chipIn,
    this.onChipIn,
    this.preselect,
    this.hostName = '',
    this.onPreselect,
    this.movedQuestion,
    this.clashWith,
  });

  @override
  State<_RsvpView> createState() => _RsvpViewState();
}

class _RsvpViewState extends State<_RsvpView> {
  // A compact card's "who's coming" sheet is a separate route, so the card's
  // own setState never reaches it. Every change here ticks this, and the
  // sheet rebuilds on it – live answers, a host's approve, an expanded list.
  final ValueNotifier<int> _sheetTick = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _sheetTick.value++;
  }

  final TextEditingController _note = TextEditingController();
  final TextEditingController _waitNote = TextEditingController();
  // The host answering one question for one person: "<question>|<member>".
  final TextEditingController _askEdit = TextEditingController();
  String _askEditing = '';
  // Which question's "still to answer" list is fully expanded.
  String _asksAllOpen = '';
  // How many outstanding people a question lists before it offers "Show all".
  // A host with forty unanswered guests wants the chase, not forty taps.
  static const int _kAskOwingCap = 8;
  int _plusOnes = 0;
  // "Going" opens the plus-ones/note step before it is sent, so a guest can
  // say +1 in one motion; Maybe/No send immediately.
  bool _goingStep = false;
  final GlobalKey _goingStepKey = GlobalKey();

  // WALK 2026-10-09 F14: A NOTE STAYS UNTIL IT HAS LANDED. The step closed on
  // the tap, so an answer that never reached the server (the connection
  // dropped) took its note with it – and the next sync put the old one back.
  // With new words in it, the step now waits for the server's answer to come
  // back carrying them (`_syncFromMine` closes it), and says so if it does not.
  bool _sending = false;
  bool _unsent = false;
  Timer? _sendTimer;

  // F14, the refusal (Journey 67): "Sat 24 is full – pick other days" closed
  // the step, and opening it again prefilled from the server, which held no
  // answer – the "Making my own way" the guest had picked was gone. What a
  // Going carried is kept here until an answer lands, and the step reopens
  // with it.
  Map<String, dynamic>? _unlanded;

  void _holdUntilLanded() {
    _sendTimer?.cancel();
    setState(() {
      _confirm = '';
      _sending = true;
      _unsent = false;
    });
    _sendTimer = Timer(const Duration(seconds: 12), () {
      if (!mounted || !_sending) return;
      setState(() {
        _sending = false;
        _unsent = true;
      });
      FunnelClient.instance.track('rsvp_unsent', props: const {'step': 'going'});
    });
  }

  /// THE STEP OPENS WHERE IT CAN BE SEEN (owner, Oct 1 2026): on a device the
  /// card under Going opened below the fold, and a guest saw nothing change.
  void _showGoingStep() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _goingStepKey.currentContext;
      if (!mounted || ctx == null) return;
      final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.15,
        duration: still ? Duration.zero : const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    });
  }
  bool _showAll = false;
  // The needs draft for the Going step (CARE-PLAN §1): dietary + access
  // keys, prefilled from the event copy or the profile; "remember" writes
  // it back to the profile / participant row.
  final Set<String> _dietary = {};
  final Set<String> _access = {};
  bool _accessOpen = false;
  bool? _remember;
  bool _needsSynced = false;
  bool _needsOpen = false;
  // PHASE-PLAN §2: the travel draft for the Going step. '' = not answered.
  String _transport = '';
  int _seats = 0;
  // P2P-PLAN §2: whether this guest agreed to be NAMED to the others sorting
  // lifts. Off unless they say so – some people are fine saying out loud that
  // they need a ride and some are not, and the platform must not decide that
  // for them. The host's list is a separate thing and is not affected.
  bool _shareTransport = false;
  // GUESTS §1: a controller per head being brought, so a half-typed name
  // survives a rebuild. In "optional" the list tracks the stepper; in
  // "required" the list IS the party and the stepper is gone.
  final List<TextEditingController> _guestNames = [];

  /// UX-AUDIT-6 M1: an optional email per named plus-one, keyed by the name's
  /// own field so the two cannot drift when a row is added or removed.
  final Map<TextEditingController, TextEditingController> _guestEmails = {};

  TextEditingController _emailFor(TextEditingController name) =>
      _guestEmails.putIfAbsent(name, () => TextEditingController());

  /// The plus-ones who left an address: `[{name, email}]`. The server checks
  /// every address again; this only leaves out rows plainly without one.
  List<Map<String, String>> _companionsDraft() => [
        for (final c in _guestNames)
          if (c.text.trim().isNotEmpty && (_guestEmails[c]?.text.trim() ?? '').contains('@'))
            {'name': c.text.trim(), 'email': _guestEmails[c]!.text.trim()},
      ];
  // ASKS-PLAN §1: the draft answers to the host's own questions. Text ones
  // get a controller each (keyed by question key) so a half-typed answer
  // survives a rebuild; everything else lives in _answers as its own type.
  final Map<String, dynamic> _answers = {};
  final Map<String, TextEditingController> _answerText = {};
  bool _answersSynced = false;

  // EACH PERSON IN THE PARTY (WALK-LOG Journeys 37–38): the answers for the
  // people this guest brings to a question marked "each", one map per head
  // in order – the server keeps them under `_party`.
  final List<Map<String, dynamic>> _partyAnswers = [];

  Map<String, dynamic> _slotAnswers(int slot) {
    if (slot == 0) return _answers;
    while (_partyAnswers.length < slot) {
      _partyAnswers.add(<String, dynamic>{});
    }
    return _partyAnswers[slot - 1];
  }

  String _slotTextKey(String key, int slot) => slot == 0 ? key : '$key#$slot';

  /// What a head is called on its question: the name the guest gave, else
  /// "Guest 2".
  String _slotName(int slot) {
    final i = slot - 1;
    final typed = i < _guestNames.length ? _guestNames[i].text.trim() : '';
    return typed.isNotEmpty ? typed : 'Guest ${slot + 1}';
  }
  // The catch-up card, for somebody who is already coming and owes an
  // answer to a question the host added since.
  bool _answerOnlyOpen = false;
  // Which question's answers the host has opened. A tally tells them how the
  // night is shaping up; the names are what they act on.
  String _asksOpen = '';

  // VIRTUAL-PLAN §M4. NOT a fourth status: `going | maybe | no` is
  // load-bearing (the blast, the rail subtitle, the share card all read the
  // server's counts), and a page's `options` prop only ever NARROWS that set.
  // So a hybrid event draws FOUR buttons over the existing THREE facts, and
  // the two "going" ones differ only in the mode they carry.
  String _mode = '';

  // MULTIDAY-PLAN §4: the day numbers this guest is coming, drafted in the
  // Going step (every day by default) and edited in place once they are
  // going. Never empty while asked: the last chip cannot be switched off.
  final Set<int> _days = {};

  // DAYS-AND-SLOTS-PLAN §A2: the FULL days (a day with its own limit, at it)
  // this guest would rather wait for, picked on the same chips. Sent as a
  // place in line once they answer.
  final Set<int> _waitDays = {};

  // UX-AUDIT-4 M3: the email's answer, once it has been put in front of the
  // guest. `_confirm` is a Maybe or a Can't waiting on its one tap (Going
  // uses the Going step, which already carries every question the host
  // asked). `_preselectLive` is true from the moment the pick shows until
  // the guest sends something or puts it away – whichever it is gets
  // reported once.
  String _confirm = '';
  bool _preselectApplied = false;
  bool _preselectLive = false;

  bool get _asksCohort => widget.cohort['asked'] == true;

  String get _myMode => '${widget.cohort['mine'] ?? ''}';

  static const _labels = {'going': 'Going', 'maybe': 'Maybe', 'no': "Can't"};
  static const _icons = {
    'going': Icons.check_circle,
    'maybe': Icons.help_outline,
    'no': Icons.cancel_outlined,
  };

  @override
  void initState() {
    super.initState();
    _syncFromMine();
    _applyPreselect();
  }

  @override
  void didUpdateWidget(covariant _RsvpView old) {
    super.didUpdateWidget(old);
    // New answers from the server reach an open sheet after this frame
    // (never mid-build).
    if (widget.compact) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sheetTick.value++;
      });
    }
    // UX-AUDIT-4 M3: `mine` is a fresh map on every rebuild of the page, so
    // an identity check re-synced – and shut the open Going step – on every
    // unrelated update. Only a changed ANSWER re-syncs while the step is up.
    if (old.mine != widget.mine && !(_goingStep && _sameAnswer(old.mine, widget.mine))) _syncFromMine();
    _applyPreselect();
    if (!_goingStep &&
        (old.needs != widget.needs ||
            old.transport != widget.transport ||
            old.cohort != widget.cohort)) {
      _syncNeeds();
    }
    if (!_goingStep && old.days != widget.days) _syncDays();
    // Re-seed the question draft when the server's answer changes under us
    // (another device, a host answering along) — but never mid-edit.
    if (!_goingStep && !_answerOnlyOpen && old.asks != widget.asks) {
      _answersSynced = false;
      _syncAnswers();
    }
  }

  void _syncFromMine() {
    final m = widget.mine;
    if (m?['status'] == 'going') _unlanded = null;
    _syncNeeds();
    _syncDays();
    if (m == null) return;
    final p = m['plus_ones'];
    _plusOnes = p is int ? p : int.tryParse('$p') ?? 0;
    _seedGuestNames(m['guests']);
    final team = '${m['team'] ?? ''}';
    if (_teamName.text != team) _teamName.text = team;
    final n = '${m['note'] ?? ''}';
    if (_note.text != n) _note.text = n;
    _goingStep = false;
    _sending = false;
    _unsent = false;
    _sendTimer?.cancel();
  }

  bool _sameAnswer(Map<String, dynamic>? a, Map<String, dynamic>? b) {
    if (a == null || b == null) return a == b;
    for (final k in const ['status', 'plus_ones', 'note', 'approval']) {
      if ('${a[k]}' != '${b[k]}') return false;
    }
    return true;
  }

  /// UX-AUDIT-4 M3 — the email's answer, PICKED and not sent. Waits for the
  /// payload (an empty `counts` is a card that has not heard from the server,
  /// and an answer it already holds would otherwise shut the step again), then
  /// applies once:
  ///   * Going opens the Going step – plus-ones, which days, the needs, travel
  ///     and the host's questions – with "I'm in" one tap away.
  ///   * Maybe and Can't make it wait on one tap in a small card; Can't asks
  ///     nothing.
  /// Nothing is picked for a host, a closed or full event (Going), an answer
  /// the page does not offer, or an answer they have already given.
  void _applyPreselect() {
    final pick = widget.preselect;
    if (_preselectApplied || pick == null || widget.counts.isEmpty) return;
    _preselectApplied = true;
    if (widget.isHost || !widget.open || !widget.options.contains(pick) || _myStatus == pick) {
      _reportPreselect('dismissed', pick);
      return;
    }
    if (pick == 'going') {
      if (widget.full) {
        _reportPreselect('dismissed', pick);
        return;
      }
      _syncNeeds();
      _syncDays();
      _goingStep = true;
    } else {
      _confirm = pick;
    }
    _preselectLive = true;
    _reportPreselect('shown', pick);
  }

  // After the frame: the screen's handler may touch its own state, which it
  // cannot do in the middle of this card's build.
  void _reportPreselect(String event, String answer) {
    final cb = widget.onPreselect;
    if (cb == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => cb(event, answer));
  }

  // The pick is spent – sent, or put away. Reported once.
  void _endPreselect(String event, String answer) {
    if (!_preselectLive) return;
    _preselectLive = false;
    _reportPreselect(event, answer);
  }

  // Re-seed the name fields from the stored answer. In "optional" the list
  // is padded out to the count, so somebody who said "+2" and named one of
  // them comes back to one filled field and one empty.
  void _seedGuestNames(dynamic stored) {
    final names = stored is List ? stored.map((e) => '$e').toList() : const <String>[];
    for (int i = 0; i < names.length; i++) {
      if (i < _guestNames.length) {
        _guestNames[i].text = names[i];
      } else {
        _guestNames.add(TextEditingController(text: names[i]));
      }
    }
    // A team names exactly its teammates: one field per teammate, filled or not.
    final want = _isTeam ? widget.teamSize - 1 : (_guestNamesRequired ? names.length : _plusOnes);
    while (_guestNames.length > want && _guestNames.length > names.length) {
      _guestNames.removeLast();
    }
    while (_guestNames.length < want) {
      _guestNames.add(TextEditingController());
    }
  }

  Map<String, dynamic>? get _myNeeds =>
      widget.needs['mine'] is Map ? Map<String, dynamic>.from(widget.needs['mine'] as Map) : null;

  // Prefill once per payload (never over an open draft the guest is editing).
  void _syncNeeds() {
    if (_goingStep && _needsSynced) return;
    final mine = _myNeeds;
    _dietary
      ..clear()
      ..addAll(((mine?['dietary'] as List?) ?? const []).map((e) => '$e'));
    _access
      ..clear()
      ..addAll(((mine?['access'] as List?) ?? const []).map((e) => '$e'));
    _accessOpen = _access.isNotEmpty;
    // PHASE-PLAN §2: the travel answer prefills from the same payload. Named
    // apart from `mine` above — that one is the needs slice.
    final travel = widget.transport['mine'];
    _transport = travel is Map ? '${travel['mode'] ?? ''}' : '';
    _seats = travel is Map ? _int(travel['seats']) : 0;
    // P2P-PLAN §2: their standing answer to the consent question, so
    // re-opening the step shows what they already agreed to rather than
    // quietly resetting it to off and asking again.
    _shareTransport = travel is Map && travel['shared'] == true;
    // Which way they said they were coming, so re-opening the step does not
    // silently drop it. A plain string, not a map: there is nothing beside it.
    _mode = _myMode;
    // A Going the server refused: what it carried, where the server holds
    // nothing of its own.
    final held = _unlanded;
    if (held != null) {
      if (travel is! Map) {
        _transport = held['transport'] as String;
        _seats = held['seats'] as int;
        _shareTransport = held['share'] as bool;
      }
      if (mine == null) {
        _dietary.addAll(held['dietary'] as Set<String>);
        _access.addAll(held['access'] as Set<String>);
        _accessOpen = _access.isNotEmpty;
      }
      if (_mode.isEmpty) _mode = held['mode'] as String;
    }
    _needsSynced = true;
  }

  // The page asks only when it declared the prop AND the platform sent the
  // vocabulary — an old client or a page with no Rsvp gets neither.
  bool get _asksTransport => widget.transport['asked'] == true;

  // MULTIDAY-PLAN §4. The server's days, as it labelled them ("Fri 3").
  List<Map<String, dynamic>> get _dayList {
    final v = widget.days['days'];
    return v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  bool get _asksDays => widget.days['asked'] == true && _dayList.length > 1;

  List<int> get _allDays => [for (final d in _dayList) _int(d['n'])];

  // Their stored pick, else every day – the default is the whole event,
  // less any day that is full and not already theirs (§A2).
  void _syncDays() {
    final all = _allDays;
    final picked = _heldDays.where(all.contains).toSet();
    _days
      ..clear()
      ..addAll(picked.isEmpty ? all.where((n) => !_fullForMe(n)) : picked);
    _waitDays.clear();
  }

  // The days they already hold (going), as numbers.
  Set<int> get _heldDays {
    final mine = widget.days['mine'];
    return mine is List ? mine.map(_int).toSet() : <int>{};
  }

  // A day at its own limit that is not already theirs: they cannot pick it,
  // only wait for it.
  bool _fullForMe(int n) {
    final d = _dayList.firstWhere((d) => _int(d['n']) == n, orElse: () => const {});
    return d['full'] == true && !_heldDays.contains(n);
  }

  // The days of their place in line, when they are waiting for days.
  List<int> get _myWaitDays {
    final mine = widget.waitlist['mine'];
    final days = mine is Map ? mine['days'] : null;
    return days is List ? days.map(_int).toList() : const [];
  }

  String _dayLabels(Iterable<int> days) => [
        for (final d in _dayList)
          if (days.contains(_int(d['n']))) '${d['label'] ?? ''}',
      ].join(', ');

  List<int>? _daysDraft() => _asksDays ? (_days.toList()..sort()) : null;

  /// P2P-PLAN §2: is this draft one the platform could match to somebody?
  /// Only a lift needed and a lift offered pair up, so "own way" and an
  /// unanswered question are never asked to consent to anything — the same
  /// rule the server applies when it builds the peers list.
  bool get _matchableTransport =>
      _transport == 'need_ride' || (_transport == 'driving' && _seats > 0);

  // GUESTS §1. Same rule: the SERVER says whether names are asked for.
  bool get _asksGuestNames => widget.guests['asked'] == true;

  bool get _guestNamesRequired => widget.guests['required'] == true;

  bool get _isTeam => widget.teamSize > 1;

  // TEAMS: the team's name ("" reads as its people, "Mia & Kit").
  final TextEditingController _teamName = TextEditingController();

  int get _guestNameMax => _int(widget.guests['name_max']) > 0 ? _int(widget.guests['name_max']) : 60;

  List<String> _guestNamesDraft() => _guestNames
      .map((c) => c.text.trim())
      .where((n) => n.isNotEmpty)
      .toList();

  /// How many heads this answer is bringing. Where names are REQUIRED the
  /// party is the names — the same rule the server applies, so the button
  /// never promises a seat the write will not hold.
  int get _partySize => _guestNamesRequired ? _guestNamesDraft().length : _plusOnes;

  /// Move the stepper and keep a name field per head alongside it.
  void _setGuestCount(int n) {
    _plusOnes = n.clamp(0, widget.plusOnesMax);
    if (!_asksGuestNames) return;
    while (_guestNames.length < _plusOnes) {
      _guestNames.add(TextEditingController());
    }
    while (_guestNames.length > _plusOnes) {
      _guestNames.removeLast();
    }
  }

  List<Map<String, dynamic>> get _transportVocab {
    final v = widget.transport['vocabulary'];
    return v is List
        ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const [];
  }

  List<Map<String, dynamic>> _vocab(String group) {
    final v = widget.needs['vocabulary'];
    if (v is! List) return const [];
    return v
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => e['group'] == group)
        .toList();
  }

  String _needLabel(String key) {
    final v = widget.needs['vocabulary'];
    if (v is List) {
      for (final e in v) {
        if (e is Map && e['key'] == key) return '${e['label'] ?? key}';
      }
    }
    return key;
  }

  Map<String, dynamic> _needsDraft() => {
        'dietary': _dietary.toList(),
        'access': _access.toList(),
        'note': _note.text.trim(),
      };

  @override
  void dispose() {
    _sendTimer?.cancel();
    _note.dispose();
    _teamName.dispose();
    _waitNote.dispose();
    _askEdit.dispose();
    // ASKS-PLAN §1: one controller per text question.
    for (final controller in _answerText.values) {
      controller.dispose();
    }
    _sheetTick.dispose();
    super.dispose();
  }

  String get _myStatus => '${widget.mine?['status'] ?? ''}';
  String get _myApproval => '${widget.mine?['approval'] ?? ''}';

  // UX-AUDIT-5 L4: how many more they asked to bring, still waiting on a host.
  int get _moreAsked {
    final asked = widget.mine?['plus_ones_asked'];
    if (asked is! num) return 0;
    final p = widget.mine?['plus_ones'];
    final now = p is num ? p.toInt() : 0;
    return asked.toInt() > now ? asked.toInt() - now : 0;
  }

  // The lists are the host's to show: say what unlocks them, never a hole.
  // Say what would actually unlock it. Read the LIST gate, not the address
  // gate: an event that shows everyone the address and keeps the guest list
  // to its hosts used to promise "once you RSVP", which was never true.
  Widget _lockedLine(DesignTokens tok) {
    // THE GUEST LIST'S OWN REVEAL (Sep 27 2026): while it is pending the level
    // reads `hosts`, and this says when that ends – "only the hosts" would
    // read as for ever.
    final revealAt = DateTime.tryParse(widget.listRevealAt)?.toLocal();
    if (revealAt != null && revealAt.isAfter(DateTime.now())) {
      final day = DateFormat('EEE, MMM d').format(revealAt);
      final time = DateFormat.jm().format(revealAt);
      return _notice(tok, Icons.lock_clock_outlined, "Who's coming shows $day at $time.");
    }
    final String text;
    switch (widget.listLevel) {
      case 'hosts':
        text = "Only the hosts see who's coming.";
        break;
      case 'approval':
        text = _myApproval == 'pending'
            ? "Who's going shows once the host confirms you."
            : "Who's going shows once the host confirms your RSVP.";
        break;
      default:
        text = "Who's going shows once you RSVP.";
    }
    return _notice(tok, Icons.lock_outline, text);
  }

  // Hosts: answers waiting on a yes. Approve takes the seat; decline is
  // quiet (the guest sees a gentle line, nobody else sees the row).
  Widget _pendingList(DesignTokens tok) {
    final n = widget.pending.length;
    return Container(
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.toneSoft('warning'),
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            n == 1 ? '1 person wants in' : '$n people want in',
            style: tok.bodyStyle('sm', weight: 'bold', color: tok.toneText('warning')),
          ),
          SizedBox(height: tok.space('xtight')),
          for (final p in widget.pending)
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('xtight')),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${p['name'] ?? 'Guest'}${_int(p['plus_ones']) > 0 ? ' +${_int(p['plus_ones'])}' : ''}'
                      '${'${p['note'] ?? ''}'.isNotEmpty ? ' · ${p['note']}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle('sm'),
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.onApprove('${p['key']}', 'decline'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Not now'),
                  ),
                  FilledButton.tonal(
                    onPressed: () => widget.onApprove('${p['key']}', 'approve'),
                    style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Approve'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _tap(String status) {
    // UX-AUDIT-4 M3: tapping any answer in the row settles a waiting pick –
    // the same answer sends it, another one takes its place.
    if (_confirm.isNotEmpty) setState(() => _confirm = '');
    // "Going" opens the step (plus-ones, the needs the platform asks for,
    // a note) before it is sent; Maybe/No send immediately.
    if (status == 'going' && !_goingStep && _myStatus != 'going') {
      _syncNeeds();
      _syncDays();
      setState(() => _goingStep = true);
      _showGoingStep();
      return;
    }
    _send(status);
  }

  void _send(String status) {
    // DAYS-AND-SLOTS-PLAN §A2: only full days picked – a place in line for
    // them, and no seat to answer for.
    if (status == 'going' && _asksDays && _days.isEmpty && _waitDays.isNotEmpty) {
      widget.onWaitForDays?.call(_waitDays.toList()..sort());
      _endPreselect('sent', status);
      setState(() {
        _goingStep = false;
        _confirm = '';
        _waitDays.clear();
      });
      return;
    }
    if (status == 'going' && _asksDays && _waitDays.isNotEmpty) {
      widget.onWaitForDays?.call(_waitDays.toList()..sort());
    }
    if (status == 'going') {
      _unlanded = {
        'transport': _transport,
        'seats': _seats,
        'share': _shareTransport,
        'mode': _mode,
        'dietary': Set<String>.of(_dietary),
        'access': Set<String>.of(_access),
      };
    }
    // F14: new words in the note are the thing a failed send loses.
    final sentNote = _note.text.trim();
    final waits = status == 'going' && sentNote.isNotEmpty && sentNote != '${widget.mine?['note'] ?? ''}'.trim();
    if (status == 'going') {
      widget.onAnswer(
        'going',
        _partySize,
        _note.text.trim(),
        _needsDraft(),
        _remember ?? widget.isAccount,
        _asksTransport ? _transport : null,
        _transport == 'driving' ? _seats : 0,
        // Only meaningful for an answer that can be matched; an "own way" or
        // an unanswered one carries no consent because there is nothing to
        // name them for.
        _matchableTransport && _shareTransport,
        _asksQuestions ? _answersDraft() : null,
        _asksGuestNames ? _guestNamesDraft() : null,
        // Only ever sent from the Going step, the same rule travel and the
        // questions follow — so a Maybe, or a host answering for somebody,
        // never wipes which way that guest said they were coming.
        _asksCohort ? _mode : null,
        // MULTIDAY-PLAN §4: the days they picked, from the step only.
        _daysDraft(),
        _asksGuestNames ? _companionsDraft() : null,
        _isTeam ? _teamName.text.trim() : null,
      );
    } else {
      // A maybe has not committed to a room and a no is not coming to one, so
      // neither carries a mode. Passing null LEAVES what is stored rather
      // than clearing it, which is what makes "Maybe" after "In person"
      // non-destructive. A maybe or a no never picks days either.
      widget.onAnswer(status, 0, _note.text.trim(), null, false, null, 0, false, null, null, null, null, null, null);
    }
    _endPreselect('sent', status);
    if (waits) {
      _holdUntilLanded();
      return;
    }
    setState(() {
      _goingStep = false;
      _confirm = '';
    });
  }

  /// UX-AUDIT-4 M3: a Maybe or a Can't make it from the email, waiting on
  /// its one tap. Can't asks nothing – it says what will happen and does it.
  Widget _confirmCard(DesignTokens tok) {
    final host = widget.hostName.trim().isEmpty ? 'the host' : widget.hostName.trim();
    final no = _confirm == 'no';
    return Container(
      margin: EdgeInsets.only(top: tok.space('tight')),
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            no ? "Sorry you'll miss it – we'll let $host know." : "Not sure yet? We'll let $host know you might come.",
            style: tok.bodyStyle('sm'),
          ),
          SizedBox(height: tok.space('tight')),
          // A Wrap, so the two buttons stack on a narrow device at a large
          // text size rather than running off the card.
          Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('xtight'),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () => _send(_confirm),
                icon: Icon(no ? Icons.check : Icons.help_outline, size: 18),
                label: Text(no ? "Can't make it" : 'Maybe'),
              ),
              TextButton(
                onPressed: () {
                  _endPreselect('dismissed', _confirm);
                  setState(() => _confirm = '');
                },
                child: const Text('Not now'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // UX-AUDIT-5 M2: only for the guest whose own yes or maybe predates the
  // move, while they can still answer, and never over a step or a pick
  // already in front of them.
  bool get _showsMovedPrompt =>
      (widget.movedQuestion ?? '').trim().isNotEmpty &&
      !widget.isHost &&
      widget.open &&
      !_goingStep &&
      _confirm.isEmpty &&
      (_myStatus == 'going' || _myStatus == 'maybe');

  /// UX-AUDIT-5 M2 — "Still coming on Saturday?" One tap each: Going keeps
  /// everything they already told us (party, note, needs, travel, answers –
  /// nothing but the status and what is already stored is sent); a maybe who
  /// now says Going gets the Going step, because that is a new yes; Maybe and
  /// Can't send at once.
  Widget _movedCard(DesignTokens tok) {
    final offered = widget.options.where((o) => _labels.containsKey(o)).toList();
    return Container(
      margin: EdgeInsets.only(bottom: tok.space('tight')),
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.event_repeat, size: 18, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: Text(
                  widget.movedQuestion!.trim(),
                  style: tok.bodyStyle('sm', weight: 'bold'),
                ),
              ),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          Text(
            'The day changed after you answered.',
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
          SizedBox(height: tok.space('tight')),
          // A Wrap, so the three buttons stack on a narrow device at a large
          // text size rather than running off the card.
          Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('xtight'),
            children: [
              for (final o in offered)
                o == 'going'
                    ? FilledButton.icon(
                        onPressed: widget.full && _myStatus != 'going' ? null : () => _reconfirm(o),
                        icon: Icon(_icons[o], size: 18),
                        label: Text(_labels[o]!),
                      )
                    : OutlinedButton.icon(
                        onPressed: () => _reconfirm(o),
                        icon: Icon(_icons[o], size: 18),
                        label: Text(_labels[o]!),
                      ),
            ],
          ),
        ],
      ),
    );
  }

  void _reconfirm(String status) {
    if (status == 'going' && _myStatus == 'going') {
      // The same yes, for the new day: what they already told us stands, so
      // only the party size and note they already have ride along.
      widget.onAnswer('going', _partySize, _note.text.trim(), null, false, null, 0, false, null, null, null, null, null, null);
      return;
    }
    _tap(status);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final going = _int(widget.counts['going']);
    final headcount = _int(widget.counts['headcount']);
    final maybe = _int(widget.counts['maybe']);
    final notResponded = _int(widget.counts['not_responded']);

    // UX-AUDIT-6 M4: a DEADLINE (or the host's close) still lets a guest go
    // LOWER – fewer people, Going to Maybe to Can't – and anything higher goes
    // to the host as a request. The server decides which; the card only has
    // to keep the answers there and say how it works now.
    final lateAnswers = !widget.open &&
        !widget.isHost &&
        (widget.closedReason == 'deadline' || widget.closedReason == 'host');
    // WALK-LOG journey 6: a host could reopen answers, and answer, on an
    // event that has happened or was called off – "Reopen" changed nothing
    // (the server still said it was over) and the host's answer row sat
    // under "Can you make it?" the day after. Those are settled for everyone.
    final settled = _isOver || widget.closedReason == 'cancelled' || widget.closedReason == 'off';
    final canAnswer = widget.open || (widget.isHost && !settled) || lateAnswers;
    final poster = widget.preset == 'poster';
    final listFirst = widget.preset == 'list';

    return Container(
      padding: tok.pad(poster ? 'loose' : 'relaxed'),
      decoration: BoxDecoration(
        // The poster wears the event's own colour, softly, so it reads as an
        // invitation rather than one more card.
        color: poster ? tok.toneSoft('accent') : tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: poster ? tok.accent : tok.border, width: poster ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ..._slot(tok, widget.header, center: poster),
          if (poster) ..._posterHead(tok, going, headcount, maybe, settled) else ...[
          // RENDER-PLAN part 4: drawn in each template's real look (roomier
          // padding than the default tokens), the host's "Close RSVPs" beside
          // the title ran 9px off the card at 3.1x. It drops under the title
          // there, and the title takes more than one line at a large font.
          // With no title of its own (its section asks), the row stays for
          // the host's Close RSVPs.
          if ((!widget.compact || widget.isHost) && (_shownTitle != null || (widget.isHost && !settled))) _besideOrUnder(
            tok,
            lead: _shownTitle == null
                ? const SizedBox.shrink()
                : Row(
              children: [
                Icon(Icons.how_to_reg, size: 18, color: tok.accentInk),
                SizedBox(width: tok.space('tight')),
                Expanded(
                  child: Text(
                    _shownTitle!,
                    maxLines: MediaQuery.textScalerOf(context).scale(1).ceil(),
                    overflow: TextOverflow.ellipsis,
                    style: tok.headingStyle('h3'),
                  ),
                ),
              ],
            ),
            trailing: [
              if (widget.isHost && !settled && widget.onToggleOpen != null)
                TextButton(
                  onPressed: () => widget.onToggleOpen!(!widget.open),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: Text(widget.open ? 'Close RSVPs' : 'Reopen'),
                ),
            ],
          ),
          if ((!widget.compact || widget.isHost) && (_shownTitle != null || (widget.isHost && !settled))) SizedBox(height: tok.space('tight')),
          // The live line: "12 going · 3 maybe · 4 spots left". A compact card
          // says it under the buttons instead, as the way into the list.
          if (!widget.compact)
            Text(
              _headline(going, headcount, maybe),
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          if (widget.deadline != null && widget.open)
            Text(
              'RSVPs close ${_prettyDate(widget.deadline!)}',
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ],
          // WALK-LOG Journey 32: WHAT IT COSTS, ON THE CARD. The price was
          // said only inside the Going step, so a guest deciding whether to
          // come never saw it. The step keeps its own line; this one stands
          // while it is shut.
          if (widget.costLine.isNotEmpty && !_goingStep) ...[
            SizedBox(height: tok.space('tight')),
            _costStep(
              tok,
              // Where the spot waits for it, the money holds the spot (walk,
              // Journey 35: a race entry "held until paid" read as a tip).
              // Once they are Going the chip-in box below says it.
              line: widget.chipIn != null && !widget.isHost && _myStatus != 'going'
                  ? '${widget.costLine} · ${widget.chipIn!.required ? 'chip in to hold your spot' : 'chip in after you say yes'}'
                  : null,
            ),
          ],
          SizedBox(height: tok.space('snug')),
          // THE LIST PRESET: who's coming leads, the answer follows.
          if (listFirst) ..._listLead(tok, going, maybe, notResponded),
          if (!widget.open && (!widget.isHost || settled) && !lateAnswers) ...[
            _notice(tok, _closedIcon, _closedLine),
            // UX-AUDIT-2 H5: A DEADLINE STOPS NEW YESES, IT DOES NOT FREEZE
            // SEATS. Closing used to take the guest's own answer, their
            // check-in code and any way to back out off the card – on the
            // day they were standing at the door. The server now accepts a
            // "no" or a withdrawal after close (a freed seat moves the
            // waitlist); only new "going"/"maybe" answers are refused.
            if (_myStatus.isNotEmpty && !_isOver) _mineLine(tok, closed: true),
            if (_showsCheckIn) _checkInLine(tok),
            if (_yours.isNotEmpty && _myStatus.isNotEmpty) _yoursLines(tok),
          ] else ...[
            if (lateAnswers)
              _notice(
                tok,
                _closedIcon,
                _myStatus.isEmpty
                    ? "${_closedLine.replaceAll('.', '')} – your answer goes to the host to fit you in."
                    : "${_closedLine.replaceAll('.', '')} – you can still bring fewer or say you can't. More goes to the host.",
              ),
            if (widget.full && _myStatus != 'going') ...[
              if (_myWaitPosition != null)
                _myWaitLine(tok)
              else ...[
                _notice(tok, Icons.event_busy, "This event is full."),
                if (widget.onJoinWaitlist != null) _waitlistJoin(tok),
              ],
              SizedBox(height: tok.space('tight')),
            ] else if (_myWaitDays.isNotEmpty) ...[
              // §A2: going on some days and waiting for a full one.
              _myWaitLine(tok),
              SizedBox(height: tok.space('tight')),
            ] else if (_myWaitPosition != null && _myStatus != 'going') ...[
              // A seat freed up while they were in line: say so, and let the
              // answer row below take it (their "going" clears the spot).
              _notice(tok, Icons.celebration_outlined,
                  "A spot opened up – you're #$_myWaitPosition in line. Tap Going to take it."),
            ],
            // UX-AUDIT-5 M2: the day moved since they answered.
            if (_showsMovedPrompt) _movedCard(tok),
            // UX-AUDIT-8 L2: YOU ALREADY SAID YES TO SOMETHING THAT EVENING.
            // Above the answer row, because it is only worth anything before
            // the tap. A NOTE and never a wall - people double-book on
            // purpose, and this cannot know which one they mean to keep. It
            // goes quiet once they have said no, which is them telling the
            // platform they already know.
            if (widget.clashWith != null && canAnswer && _myStatus != 'no')
              _notice(tok, Icons.event_busy_outlined,
                  "You said yes to ${widget.clashWith} that day"),
            _withAside(tok, _answerRow(tok, canAnswer, large: poster)),
            if (_goingStep) _goingStepCard(tok),
            if (_confirm.isNotEmpty && !_goingStep) _confirmCard(tok),
            if (_myStatus.isNotEmpty && !_goingStep) _mineLine(tok),
            // SETTINGS-PLAN §4: the way to pay it, once they have said yes.
            if (!_goingStep && _showsChipIn) _chipInLine(tok),
            if (!_goingStep && widget.chipIn != null && _myStatus == 'going' && widget.mine?['paid'] == true)
              _notice(
                tok,
                Icons.check_circle_outline,
                // WALK-LOG Journey 32: paid, still waiting, and the room filled
                // first – say so, rather than "waiting for the host" for ever.
                _myApproval == 'pending' && widget.full
                    ? "Your chip-in arrived, but the event filled first – the host will sort it out with you."
                    : 'Your chip-in arrived – thanks!',
              ),
            // Paid, then can't come (walk, Journey 35): told nothing about the
            // money. The host's desk offers "Paid back"; the guest hears that
            // it is the host's to sort, in plain words.
            if (!_goingStep && widget.chipIn != null && _myStatus == 'no' && widget.mine?['paid'] == true)
              _notice(tok, Icons.info_outline, "You'd already chipped in – the host can see that and will sort it out with you."),
            // UX-AUDIT-3 M6: a regular answers once for the whole series. Shown
            // to anyone going, and to anyone who already has it on (so "Can't"
            // this week never hides the way to turn it off).
            if (!_goingStep && widget.onEvery != null && (_myStatus == 'going' || widget.every))
              _everyLine(tok),
            if (!_goingStep && _showsCheckIn) _checkInLine(tok),
            if (!_goingStep && _yours.isNotEmpty && _myStatus.isNotEmpty) _yoursLines(tok),
            // ASKS-PLAN §1: they are coming and still owe an answer — most
            // often because the host added the question after they said yes.
            if (!_goingStep && _myStatus == 'going') _answerPrompt(tok),
            // A wait on their own chip-in is said by the Chip in line above.
            if (_myApproval == 'pending' &&
                widget.mine?['chip_in_wait'] != true &&
                !(widget.chipIn != null && widget.mine?['paid'] == true && widget.full))
              _notice(tok, Icons.hourglass_top, "Waiting for the host to confirm you – you'll see the details once they do."),
            if (_myApproval == 'declined')
              _notice(tok, Icons.info_outline, "The host is keeping this one small – thanks for asking."),
            // UX-AUDIT-5 L4: they were let in, then asked to bring more.
            if (_myApproval == 'approved' && _moreAsked > 0)
              _notice(
                tok,
                Icons.hourglass_top,
                "Waiting for the host to say yes to ${_moreAsked == 1 ? '1 more' : '$_moreAsked more'} – you're in either way.",
              ),
          ],
          if (!widget.isHost && !_goingStep && widget.onMessageHost != null) _hostLine(tok),
          if (widget.compact) ...[
            _seeWho(tok, going, headcount, maybe, notResponded),
            // Counts for everyone, as on the full card – small, and the
            // group's travel and days are worth knowing before a tap.
            _transportLine(tok),
            _daysCounts(tok),
          ] else ..._fullTail(tok, going, maybe, notResponded, skipList: listFirst),
          ..._slot(tok, widget.footer, center: poster),
        ],
      ),
    );
  }

  /// A slot's blocks as the host or Mimi placed them (COMPONENT-CONTRACT-PLAN
  /// §4). Nothing at all when the slot is empty, so a card with no slots looks
  /// exactly as it did.
  List<Widget> _slot(DesignTokens tok, List<Widget> blocks, {bool center = false}) {
    if (blocks.isEmpty) return const [];
    final pad = EdgeInsets.symmetric(vertical: tok.space('xtight'));
    return [
      for (final b in blocks)
        Padding(
          padding: pad,
          child: center ? Align(alignment: Alignment.topCenter, child: b) : b,
        ),
    ];
  }

  /// The aside slot: beside the answer where there is room, under it where
  /// there is not.
  Widget _withAside(DesignTokens tok, Widget answer) {
    if (widget.aside.isEmpty) return answer;
    final gap = tok.space('snug');
    final aside = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: widget.aside,
    );
    return LayoutBuilder(
      builder: (context, c) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        if (c.maxWidth.isFinite && c.maxWidth >= 520 * scale) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(flex: 3, child: answer),
              SizedBox(width: gap),
              Expanded(flex: 2, child: aside),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [answer, SizedBox(height: gap), aside],
        );
      },
    );
  }

  /// THE POSTER: an invitation. The question large and centred, the count as
  /// the line under it in the event's accent, the host's close control below.
  List<Widget> _posterHead(DesignTokens tok, int going, int headcount, int maybe, bool settled) {
    Widget centred(Widget w) => Align(alignment: Alignment.topCenter, child: w);
    final title = _shownTitle;
    return [
      if (title != null)
        centred(Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: tok.headingStyle('h2'),
        )),
      SizedBox(height: tok.space('tight')),
      centred(Text(
        _headline(going, headcount, maybe),
        textAlign: TextAlign.center,
        style: tok.headingStyle('h4', color: tok.accentInk),
      )),
      if (widget.deadline != null && widget.open)
        centred(Text(
          'RSVPs close ${_prettyDate(widget.deadline!)}',
          textAlign: TextAlign.center,
          style: tok.bodyStyle('xs', color: tok.textMuted),
        )),
      if (widget.isHost && !settled && widget.onToggleOpen != null)
        centred(TextButton(
          onPressed: () => widget.onToggleOpen!(!widget.open),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          child: Text(widget.open ? 'Close RSVPs' : 'Reopen'),
        )),
    ];
  }

  /// THE LIST PRESET's lead: who's coming (or what unlocks it), above the
  /// answer. `_fullTail` leaves the list out for this preset.
  List<Widget> _listLead(DesignTokens tok, int going, int maybe, int notResponded) {
    if (!widget.showList || widget.compact) return const [];
    return [
      if (widget.listsLocked) _lockedLine(tok) else _peopleList(tok, going, maybe, notResponded),
      SizedBox(height: tok.space('snug')),
    ];
  }

  /// Everything under the answer on the full card: the host's queues, the
  /// guest list, and the group's needs, travel, days and answers. A compact
  /// card shows the same widgets in its "who's coming" sheet.
  List<Widget> _fullTail(DesignTokens tok, int going, int maybe, int notResponded, {bool skipList = false}) => [
          if (widget.isHost && widget.pending.isNotEmpty) ...[
            SizedBox(height: tok.space('snug')),
            _pendingList(tok),
          ],
          if (widget.isHost && _waitRows.isNotEmpty) ...[
            SizedBox(height: tok.space('snug')),
            _waitingList(tok),
          ],
          if (widget.showList && !skipList) ...[
            SizedBox(height: tok.space('snug')),
            if (widget.listsLocked) _lockedLine(tok) else _peopleList(tok, going, maybe, notResponded),
          ],
          if (widget.isHost) _needsList(tok),
          // PHASE-PLAN §2: the group's travel as one line, for everyone —
          // counts only. Who needs a lift is the host's list, and the
          // server has already stripped the names for anyone else.
          _transportLine(tok),
          if (widget.isHost) _transportList(tok),
          // MULTIDAY-PLAN §4: who is there each day, as counts – safe for
          // everyone, like the travel line. Who picked which days is the
          // host's, and the server has already emptied it for anyone else.
          _daysCounts(tok),
          // P2P-PLAN §2: and the guest's half of that list — the others
          // sorting a lift who agreed to be named, which the server has
          // already narrowed to this viewer. Hosts have the fuller list
          // directly above, so this would only repeat it for them.
          if (!widget.isHost) _transportPeers(tok),
          // The answers to the host's own questions are the host's alone —
          // the server has already stripped the tally for everyone else, so
          // this is belt to that brace.
          if (widget.isHost) _asksList(tok),
          // ...except the counts the host chose to SHOW ("Show the running
          // count on the page"): numbers only, never names, under the answer
          // for everybody else. Hosts read them in the list above.
          if (!widget.isHost) _publishedCounts(tok),
        ];

  /// THE COMPACT CARD'S WAY IN: the live line ("12 going · 3 maybe") and,
  /// when there is anything to see, "See who's coming" opening the list.
  /// Before anyone has answered it is the page's own empty line – the host's
  /// words, an invitation rather than a report.
  Widget _seeWho(DesignTokens tok, int going, int headcount, int maybe, int notResponded) {
    final line = _headline(going, headcount, maybe);
    final hostQueue = widget.isHost &&
        (widget.pending.isNotEmpty || _waitRows.isNotEmpty || widget.notResponded.isNotEmpty);
    // A LOCKED list is not a list to open. Before this viewer may see names,
    // the sheet held one lock line in a panel the height of the screen (walk,
    // Sep 22); the card says the same thing in place now, under the count.
    final hasList = (going > 0 || maybe > 0) && widget.showList && !widget.listsLocked;
    final opens = hasList || hostQueue || widget.isHost;
    final pad = EdgeInsets.only(top: tok.space('snug'));
    if (!opens) {
      final empty = going == 0 && maybe == 0 && _untouched && widget.emptyWidget != null;
      final locked = !empty && widget.showList && widget.listsLocked;
      return Padding(
        padding: pad,
        child: empty
            ? widget.emptyWidget!
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(line, style: tok.bodyStyle('sm', color: tok.textMuted)),
                  if (locked) ...[
                    SizedBox(height: tok.space('xtight')),
                    _lockedLine(tok),
                  ],
                ],
              ),
      );
    }
    final label = widget.isHost ? 'See answers' : "See who's coming";
    return Padding(
      padding: pad,
      child: Semantics(
        button: true,
        label: '$line. $label',
        excludeSemantics: true,
        // The node carries the tap itself (WALK-LOG journey 7).
        onTap: () => _openWho(tok),
        child: InkWell(
          borderRadius: tok.brFor('control'),
          onTap: () => _openWho(tok),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
            // Beside at ordinary sizes, the way in drops under the line at the
            // largest text – the house rule for a line and its action.
            child: _besideOrUnder(
              tok,
              lead: Row(
                children: [
                  Icon(Icons.people_outline, size: 16, color: tok.textMuted),
                  SizedBox(width: tok.space('tight')),
                  Expanded(
                    child: Text(line, style: tok.bodyStyle('sm', color: tok.textMuted)),
                  ),
                ],
              ),
              trailing: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(label, style: tok.bodyStyle('sm', weight: 'semibold', color: tok.text)),
                    ),
                    Icon(Icons.chevron_right, size: 18, color: tok.textMuted),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openWho(DesignTokens tok) {
    showAdaptiveSheet<void>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      showDragHandle: true,
      backgroundColor: tok.surface,
      sheetHeightFactor: 0.85,
      maxWidth: 480,
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: _sheetTick,
        builder: (ctx, _, _) {
          if (!mounted) return const SizedBox.shrink();
          final going = _int(widget.counts['going']);
          final headcount = _int(widget.counts['headcount']);
          final maybe = _int(widget.counts['maybe']);
          final notResponded = _int(widget.counts['not_responded']);
          return Material(
            color: tok.surface,
            child: SingleChildScrollView(
              padding: tok.pad('relaxed'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  widget.titleEdit?.call(widget.title.isEmpty ? _defaultTitle : widget.title, tok.headingStyle('h3')) ??
                      Text(
                        widget.title.isEmpty ? _defaultTitle : widget.title,
                        style: tok.headingStyle('h3'),
                      ),
                  SizedBox(height: tok.space('xtight')),
                  Text(_headline(going, headcount, maybe), style: tok.bodyStyle('sm', color: tok.textMuted)),
                  ..._fullTail(tok, going, maybe, notResponded),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// ARCHIVE-PLAN §4.2: the words for a closed RSVP, which is now five
  /// different facts and used to be two. `over` and `ended` are the ones that
  /// matter here - on an after page this line sits directly above the guest
  /// list, so it should read as the event being done rather than as a door
  /// somebody shut.
  String get _closedLine {
    switch (widget.closedReason) {
      case 'cancelled':
        return 'This event was called off.';
      // F77 (Journey 65): one session of a series, called off by the host.
      case 'off':
        return 'This one is called off.';
      case 'ended':
        return _showsRoster
            ? "That was the last one – here's who came."
            : 'That was the last one.';
      case 'over':
        return _showsRoster
            ? "This one's done – here's who came."
            : "This one's done.";
      case 'deadline':
        return 'RSVPs closed at the deadline.';
      case 'host':
        return 'RSVPs are closed.';
      default:
        // An older server sends no reason: fall back to what it used to say.
        return widget.closedByHost
            ? 'RSVPs are closed.'
            : 'RSVPs closed at the deadline.';
    }
  }

  bool get _isOver =>
      widget.closedReason == 'over' || widget.closedReason == 'ended';

  /// Whether this viewer is actually about to be shown the list. The line and
  /// the title only promise a roster when one is really there — a page that
  /// declared `show_list: false`, or a viewer the guest-list gate does not
  /// admit, gets the shorter sentence.
  bool get _showsRoster => widget.showList && !widget.listsLocked;

  IconData get _closedIcon => _isOver
      ? Icons.check_circle_outline
      : (widget.closedReason == 'cancelled' || widget.closedReason == 'off'
            ? Icons.event_busy
            : Icons.lock_outline);

  /// Only the FALLBACK, for a card that declared no title. Before the event
  /// a declared title is the page's own words and stands; once it is over,
  /// [_shownTitle] replaces even a declared one ("Who came", or none) – a
  /// question about coming stops being asked. "Are you in?" over a guest list
  /// of an event that has happened is the one reading the node cannot carry.
  String get _defaultTitle =>
      (_isOver && _showsRoster) ? 'Who came' : 'Are you in?';

  /// The card's title, or null for none. WALK-LOG journey 6 (owner): the
  /// page's own "Can you make it?" still asked the day after. A question
  /// about coming stops being asked once there is nothing left to come to –
  /// the card is "Who came" while it shows the list, and otherwise has no
  /// title, the done line under it saying what happened.
  String? get _shownTitle {
    if (_isOver) return _showsRoster ? 'Who came' : null;
    if (widget.closedReason == 'cancelled' || widget.closedReason == 'off') return null;
    // Its section already asks ("Are you coming?" over "Are you coming?").
    if (_TitledSectionScope.of(context)) return null;
    return widget.title.isEmpty ? _defaultTitle : widget.title;
  }

  bool get _named => widget.roster == 'named' && !widget.listsLocked;

  /// The named line, or null when there is nothing to name.
  ///
  /// Reads the lists the payload already sends — no extra round trip, and it
  /// inherits the guest-list gate for free, because a viewer the gate does not
  /// admit receives empty lists and falls back to the tally.
  ///
  /// Only the first few names, and a count for the rest: eight names is the
  /// top of the band and already a long sentence.
  String? _namedLine() {
    String? clause(List<Map<String, dynamic>> people, String one, String many) {
      final names = people
          .map((p) => '${p['name'] ?? ''}'.trim())
          .where((n) => n.isNotEmpty)
          .toList();
      if (names.isEmpty) return null;
      if (names.length == 1) return '${names.first} $one';
      final shown = names.take(3).toList();
      final rest = names.length - shown.length;
      final list = rest > 0
          ? '${shown.join(', ')} and $rest more'
          : '${shown.sublist(0, shown.length - 1).join(', ')} and ${shown.last}';
      return '$list $many';
    }

    final parts = <String?>[
      clause(widget.going, "is in", "are in"),
      clause(widget.maybe, "might", "might"),
      clause(widget.notResponded, "hasn't said", "haven't said"),
    ].whereType<String>().toList();

    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _spotsWords(int left) => left <= 0 ? 'Full' : (left == 1 ? '1 spot left' : '$left spots left');

  // TEAMS: the room in teams – the spots are people, a team takes its size.
  String _roomWords(int left) {
    if (widget.teamSize <= 1) return _spotsWords(left);
    final teams = left ~/ widget.teamSize;
    return teams <= 0 ? 'Full' : (teams == 1 ? 'Room for 1 more team' : 'Room for $teams more teams');
  }

  String _headline(int going, int headcount, int maybe) {
    // NAMED presentation: the names ARE the tally, so the counts come off. The
    // waiting clause goes with them; the spots stay (walk, Journey 15 – see
    // below), because nobody can count the room from the names.
    //
    // PLUS-ONES ARE DELIBERATELY LEFT ALONE, and this is a divergence from
    // §4.2's own sentence, which lists them with capacity and the waitlist as
    // things to hide. They are not the same kind of thing: capacity and the
    // waitlist are the platform describing a crowd, and a plus-one is a fact a
    // guest supplied. Hiding it on a dinner for six where two are bringing
    // partners loses four people from the host's count — a regression wearing
    // a refinement's clothes.
    if (_named) {
      final line = _namedLine();
      // THE ROOM IS NOT ARITHMETIC FROM NAMES (walk, Journey 15): "1 going ·
      // 2 spots left" turned into names at the second yes and the last spot
      // went unsaid – the moment it matters most. Names say who; only the
      // cap says how much room is left, so a capped event keeps it.
      if (line != null) {
        final room = (!_isOver && widget.capacity != null && widget.capacity! > 0) ? _roomWords(widget.spotsLeft ?? 0) : null;
        return room == null ? line : '$line · $room';
      }
    }
    // Once it has happened the card says who CAME – the memory's own number
    // (`came_total`), not the answers (WALK-LOG journey 6: "6 going · 1
    // maybe" under "here's who came", beside a memory saying 9).
    final came = (widget.counts['came_total'] as num?)?.toInt() ?? 0;
    if (_isOver && came > 0) return '$came came';
    final parts = <String>[];
    if (going > 0) parts.add('$headcount going');
    if (maybe > 0) parts.add('$maybe maybe');
    // Answers the room is holding (walk, Journey 35): a Going waiting on its
    // chip-in has a seat – the spots below already count it – so the tally
    // says so rather than "Nobody's answered yet".
    final pending = (widget.counts['pending'] as num?)?.toInt() ?? 0;
    if (!_isOver && pending > 0) {
      parts.add(widget.chipIn?.required == true ? '$pending holding a spot' : '$pending waiting for the host');
    }
    // Spots and the waiting line are about getting IN. Once the event has
    // happened there is nothing to get into, and "4 spots left" on an archive
    // reads as a page that has not noticed.
    if (!_isOver && widget.capacity != null && widget.capacity! > 0) {
      parts.add(_roomWords(widget.spotsLeft ?? 0));
    }
    final waiting = _int(widget.waitlist['count']);
    if (!_isOver && waiting > 0) parts.add('$waiting waiting');
    if (parts.isEmpty) return _isOver ? 'Nobody answered' : "Nobody's answered yet";
    return parts.join(' · ');
  }

  // ── the waitlist (platform-owned overflow) ──────────────────────────────

  int? get _myWaitPosition {
    final mine = widget.waitlist['mine'];
    return mine is Map ? int.tryParse('${mine['position']}') : null;
  }

  String? get _myWaitId {
    final mine = widget.waitlist['mine'];
    return mine is Map ? mine['id']?.toString() : null;
  }

  List<Map<String, dynamic>> get _waitRows {
    final rows = widget.waitlist['rows'];
    return rows is List ? rows.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  /// Your place in line, with the way out.
  Widget _myWaitLine(DesignTokens tok) {
    final pos = _myWaitPosition ?? 0;
    final id = _myWaitId;
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Row(
        children: [
          Icon(Icons.hourglass_top, size: 16, color: tok.textMuted),
          SizedBox(width: tok.space('tight')),
          Expanded(
            child: Text(
              _myWaitDays.isNotEmpty
                  ? "You're waiting for ${_dayLabels(_myWaitDays)}${pos > 1 ? ' – #$pos in line' : ''}. You hear the moment a spot opens."
                  : pos == 1
                      ? "You're next in line – you'll hear from us when a spot opens up."
                      : "You're #$pos on the waitlist.",
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ),
          if (id != null && widget.onLeaveWaitlist != null)
            TextButton(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => widget.onLeaveWaitlist!(id),
              child: const Text('Leave'),
            ),
        ],
      ),
    );
  }

  /// §A2: can this row come in now? A whole-event place while the event has
  /// room; a place for days while any of those days has room.
  bool _rowOpen(Map<String, dynamic> r, bool eventOpen) {
    final days = r['days'];
    if (days is! List || days.isEmpty) return eventOpen;
    return days.map(_int).any((n) => !_dayList.any((d) => _int(d['n']) == n && d['full'] == true));
  }

  /// Hosts: the line, in order. "Let them in" admits that person (`onAdmit`:
  /// on the days they wait for, their waiting row dropped); the trailing x
  /// removes them.
  Widget _waitingList(DesignTokens tok) {
    final rows = _waitRows;
    final open = (widget.spotsLeft ?? 0) > 0 || widget.capacity == null;
    return Container(
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.toneSoft('info'),
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            rows.length == 1 ? '1 waiting' : '${rows.length} waiting',
            style: tok.bodyStyle('sm', weight: 'bold', color: tok.toneText('info')),
          ),
          if (!open)
            Text(
              "Full right now – they'll be offered the next seat that opens.",
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          SizedBox(height: tok.space('xtight')),
          for (final r in rows)
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('xtight')),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${r['position'] ?? ''}. ${r['name'] ?? 'Guest'}'
                      // F95: who comes with them ("Night Owls, +1").
                      '${'${r['party_label'] ?? ''}'.isNotEmpty ? ' · ${r['party_label']}' : ''}'
                      // §A2: the days they wait for, when not the whole event.
                      '${'${r['days_label'] ?? ''}'.isNotEmpty ? ' · for ${r['days_label']}' : ''}'
                      '${'${r['note'] ?? ''}'.isNotEmpty ? ' · ${r['note']}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle('sm'),
                    ),
                  ),
                  if ('${r['key'] ?? ''}'.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: _rowOpen(r, open)
                          ? () => widget.onAdmit != null ? widget.onAdmit!('${r['key']}') : widget.onAnswerFor('${r['key']}', 'going')
                          : null,
                      child: const Text('Let them in'),
                    ),
                  if (widget.onLeaveWaitlist != null && r['id'] != null)
                    IconButton(
                      tooltip: 'Remove from the waitlist',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () => widget.onLeaveWaitlist!('${r['id']}'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _notice(DesignTokens tok, IconData icon, String text) {
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tok.textMuted),
          SizedBox(width: tok.space('tight')),
          Expanded(child: Text(text, style: tok.bodyStyle('sm', color: tok.textMuted))),
        ],
      ),
    );
  }

  /// The buttons, as (status, mode) pairs.
  ///
  /// Ordinarily one per declared option. On a HYBRID event the single "going"
  /// button splits into two that write the same status with different modes —
  /// one tap, not a second question, which is the whole reason this is not a
  /// step like travel is. Derived from `widget.options` rather than replacing
  /// it, so a page that narrows the answer set keeps its narrowing.
  List<(String, String)> get _answerOptions => [
    for (final o in widget.options)
      if (o == 'going' && _asksCohort) ...[
        ('going', 'in_person'),
        ('going', 'online'),
      ] else
        (o, ''),
  ];

  Widget _answerRow(DesignTokens tok, bool enabled, {bool large = false}) {
    final full = widget.full;
    final opts = _answerOptions;
    Widget button((String, String) o, {bool stacked = false}) => _answerButton(
          tok,
          o.$1,
          mode: o.$2,
          stacked: stacked,
          large: large,
          // A cohort button is selected only when the stored mode matches
          // it — otherwise both would light up for anyone who is going.
          // Mid-step it follows the draft, so tapping one visibly moves
          // the selection before anything is sent.
          // A waiting pick from the email lights its own button instead.
          selected: o.$2.isEmpty
              ? (_confirm.isNotEmpty ? _confirm == o.$1 : (_myStatus == o.$1 || (_goingStep && o.$1 == 'going')))
              : (_goingStep ? _mode == o.$2 : (_myStatus == 'going' && _myMode == o.$2)),
          enabled: enabled && !(o.$1 == 'going' && full && _myStatus != 'going'),
        );
    final gap = tok.space('tight');
    // SIDE BY SIDE WHEN THE WORDS FIT, ONE UNDER ANOTHER WHEN THEY DO NOT
    // (EVENT-PAGE-PLAN §3). In the opening banner the card is narrower than a
    // section, and at iOS's largest text three buttons across broke "Going"
    // into "G / oi / ng". Measured, not guessed: the widest label at the
    // device's own text size against the width each button would get.
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth.isFinite && opts.isNotEmpty) {
          final scaler = MediaQuery.textScalerOf(context);
          final style = tok.bodyStyle(large ? 'md' : 'sm', weight: 'bold');
          var widest = 0.0;
          for (final o in opts) {
            final label = o.$2.isEmpty ? (_labels[o.$1] ?? o.$1) : (_cohortLabels[o.$2] ?? o.$2);
            for (final word in label.split(' ')) {
              final tp = TextPainter(
                text: TextSpan(text: word, style: style),
                textDirection: TextDirection.ltr,
                textScaler: scaler,
              )..layout();
              if (tp.width > widest) widest = tp.width;
            }
          }
          final each = (c.maxWidth - gap * (opts.length - 1)) / opts.length;
          final inner = each - tok.pad(large ? 'normal' : 'snug').horizontal - 2;
          if (widest > inner) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, o) in opts.indexed) ...[
                  button(o, stacked: true),
                  if (i != opts.length - 1) SizedBox(height: gap),
                ],
              ],
            );
          }
        }
        return Row(
          children: [
            for (final (i, o) in opts.indexed) ...[
              Expanded(child: button(o)),
              if (i != opts.length - 1) SizedBox(width: gap),
            ],
          ],
        );
      },
    );
  }

  static const _cohortLabels = {'in_person': 'In person', 'online': 'Online'};
  static const _cohortIcons = {
    'in_person': Icons.place_outlined,
    'online': Icons.videocam_outlined,
  };

  Widget _answerButton(
    DesignTokens tok,
    String status, {
    required bool selected,
    required bool enabled,
    String mode = '',
    bool stacked = false,
    bool large = false,
  }) {
    final tone = status == 'going' ? 'success' : (status == 'maybe' ? 'warning' : 'neutral');
    // On the poster's tinted card an unpicked answer is the card's surface,
    // not the inset grey, which reads muddy over the event's colour.
    final color = selected ? tok.toneSoft(tone) : (large ? tok.surface : tok.surfaceInset);
    final fg = selected ? tok.toneText(tone) : tok.text;
    return InkWell(
      borderRadius: tok.brFor('control'),
      // Picking a cohort button records the draft mode and then does exactly
      // what "Going" always did — including opening the step, so the plus-one
      // and the note are still asked for.
      onTap: enabled
          ? () {
              if (mode.isNotEmpty) setState(() => _mode = mode);
              _tap(status);
            }
          : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: Container(
          padding: tok.pad(large ? 'normal' : 'snug'),
          decoration: BoxDecoration(
            color: color,
            borderRadius: tok.brFor('control'),
            border: Border.all(color: selected ? tok.toneText(tone) : tok.border),
          ),
          // Stacked buttons are full-width rows: the icon beside the word.
          child: Flex(
            direction: stacked ? Axis.horizontal : Axis.vertical,
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(mode.isEmpty ? _icons[status] : _cohortIcons[mode], size: large ? 24 : 20, color: fg),
              stacked ? SizedBox(width: tok.space('tight')) : SizedBox(height: tok.space('xtight')),
              Flexible(
                child: Text(
                  mode.isEmpty ? (_labels[status] ?? status) : (_cohortLabels[mode] ?? mode),
                  style: tok.bodyStyle(large ? 'md' : 'sm', weight: selected ? 'bold' : 'semibold', color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── chip-in (SETTINGS-PLAN §4) ──────────────────────────────────────────

  /// A guest who said yes and has not been marked paid – the one person the
  /// button is for. Hosts see their own event's People for who has paid.
  bool get _showsChipIn =>
      widget.chipIn != null &&
      !widget.isHost &&
      _myStatus == 'going' &&
      widget.mine?['paid'] != true &&
      _myApproval != 'declined';

  bool _chipInShownSent = false;

  /// The button to the host's own Venmo, Cash App or PayPal, the amount and
  /// the event's name filled in where the provider takes them. Under the
  /// gate it says what the wait is for; nothing here is sent to Mimi but the
  /// funnel's "shown" and "tapped".
  Widget _chipInLine(DesignTokens tok) {
    final c = widget.chipIn!;
    final waiting = widget.mine?['chip_in_wait'] == true;
    final host = widget.hostName.trim().isEmpty ? 'the host' : widget.hostName.trim();
    // THE PRICE IS PER PERSON, so a party pays for everyone in it: going +1
    // at $25 a head was asked for $25 (WALK-LOG Journey 38, Found broken 5).
    final party = 1 + (int.tryParse('${widget.mine?['plus_ones'] ?? 0}') ?? 0).clamp(0, 99);
    final total = c.amount == null ? null : c.amount! * party;
    final totalText = total == null ? '' : (party > 1 ? Formatters.apply(total, 'currency') : c.amountText);
    final what = totalText.isEmpty ? 'chip in' : 'chip in $totalText';

    if (!_chipInShownSent) {
      _chipInShownSent = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onChipIn?.call('shown', {'required': c.required, 'providers': c.handles.length});
      });
    }

    void pay(String provider) {
      openExternalUrl(_ChipIn.url(provider, c.handles[provider]!, total, c.note));
      widget.onChipIn?.call('tapped', {'provider': provider, 'required': c.required});
    }

    final one = c.handles.length == 1;
    return Container(
      key: const ValueKey('rsvp-chip-in'),
      margin: EdgeInsets.only(top: tok.space('tight')),
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(waiting ? Icons.hourglass_top : Icons.volunteer_activism_outlined, size: 18, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              Expanded(
                child: Text(
                  waiting
                      ? '${what[0].toUpperCase()}${what.substring(1)} to hold your spot – $host lets you in once it arrives.'
                      : (totalText.isEmpty
                          ? 'Chip in what you like for this.'
                          : party > 1
                          ? 'Chip in $totalText for the $party of you.'
                          : 'Chip in $totalText for this.'),
                  style: tok.bodyStyle('sm', weight: 'semibold'),
                ),
              ),
            ],
          ),
          SizedBox(height: tok.space('tight')),
          Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('tight'),
            children: [
              for (final (i, p) in c.handles.keys.indexed)
                i == 0
                    ? FilledButton.icon(
                        key: ValueKey('rsvp-chip-in-$p'),
                        style: FilledButton.styleFrom(backgroundColor: tok.accent, foregroundColor: tok.onAccent),
                        onPressed: () => pay(p),
                        icon: const Icon(Icons.open_in_new, size: 16),
                        label: Text(one ? 'Chip in on ${_ChipIn.providers[p]}' : _ChipIn.providers[p]!),
                      )
                    : OutlinedButton(
                        key: ValueKey('rsvp-chip-in-$p'),
                        onPressed: () => pay(p),
                        child: Text(_ChipIn.providers[p]!),
                      ),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          Text(
            'It goes straight to $host – Mimi never holds the money.',
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
        ],
      ),
    );
  }

  // UX-AUDIT-7 M1. Says the price and nothing else: whether there is a way to
  // pay it on the page is the page's business, and a card that promised one
  // where none existed would be the same broken promise from the other side.
  // (Chip-in is the exception that proves it: the platform knows that way
  // exists, so the Going step says so – SETTINGS-PLAN §4.)
  Widget _costStep(DesignTokens tok, {String? line}) {
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Row(
        children: [
          Icon(Icons.payments_outlined, size: 16, color: tok.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              line ?? widget.costLine,
              key: const ValueKey('rsvp-cost'),
              style: tok.bodyStyle('sm', color: tok.text),
            ),
          ),
        ],
      ),
    );
  }

  Widget _goingStepCard(DesignTokens tok) {
    return Container(
      key: _goingStepKey,
      margin: EdgeInsets.only(top: tok.space('tight')),
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // UX-AUDIT-7 M1: WHAT IT COSTS, BEFORE THEY COMMIT. A price a host
          // sets in Settings reached guests as a line in the details and
          // nowhere else – so somebody could say yes without ever being told,
          // and then get chased for money they never agreed to. The moment the
          // guest commits is the moment the price matters.
          if (widget.costLine.isNotEmpty) _costStep(tok),
          // SETTINGS-PLAN §4: and how it is paid, said before they commit.
          if (widget.chipIn case final c? when !widget.isHost)
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('tight')),
              child: Text(
                c.required
                    ? "You chip in after you say yes – your spot is held once it arrives."
                    : (c.amount == null ? 'You can chip in what you like after you say yes.' : 'You can chip in after you say yes.'),
                key: const ValueKey('rsvp-chip-in-before'),
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ),
          // MULTIDAY-PLAN §4: which days, first – it is part of saying yes.
          _daysStep(tok),
          _guestsStep(tok),
          _needsStep(tok),
          _transportStep(tok),
          _asksStep(tok),
          TextField(
            controller: _note,
            maxLength: 140,
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              hintText: widget.noteLabel.isEmpty ? 'Anything else the host should know? (optional)' : widget.noteLabel,
              border: const OutlineInputBorder(),
            ),
            style: tok.bodyStyle('sm'),
          ),
          // UX-AUDIT-6 L2: said out loud exactly when it is true – the guest
          // list is open and shown, so anybody who can open this event (on a
          // public event, strangers) reads their name. Any narrower setting
          // is already explained where the list is locked.
          if (widget.listLevel == 'open' && widget.showList) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              'Everyone who opens this event will see your name.',
              key: const ValueKey('rsvp-name-public'),
              style: tok.bodyStyle('xs', color: tok.textFaint),
            ),
          ],
          // F14: the answer did not come back – the step, and its words, are
          // still here to send again.
          if (_unsent) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              "That didn't go through – your answer is still here. Check your connection and tap again.",
              key: const ValueKey('rsvp-unsent'),
              style: tok.bodyStyle('xs', color: tok.toneInk('danger')),
            ),
          ],
          SizedBox(height: tok.space('tight')),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _sending ? null : () => _send('going'),
                  icon: _sending
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.check, size: 18),
                  label: Text(_sending
                      ? 'Sending…'
                      : (_isTeam ? "We're in" : (_partySize > 0 ? "I'm in, +$_partySize" : "I'm in"))),
                ),
              ),
              SizedBox(width: tok.space('tight')),
              TextButton(
                onPressed: () {
                  _endPreselect('dismissed', 'going');
                  setState(() {
                    _goingStep = false;
                    _unsent = false;
                  });
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── who they are bringing (GUESTS §1) ───────────────────────────────────
  //
  // ONE declaration, three shapes. "off" is the bare stepper this has always
  // been. "optional" keeps the stepper and puts a name field beside each
  // head, so a guest who knows one of two names can give it. "required" drops
  // the stepper entirely — the party IS the list, because a count nobody can
  // put a name to is exactly what that event said it would not take.
  Widget _guestsStep(DesignTokens tok) {
    if (_isTeam) return _teamStep(tok);
    if (!widget.plusOnesAllowed) return const SizedBox.shrink();

    final label = Text('Bringing anyone?', style: tok.bodyStyle('sm', weight: 'semibold'));

    if (!_asksGuestNames) {
      return Row(
        children: [
          Expanded(child: label),
          IconButton(
            onPressed: _plusOnes > 0 ? () => setState(() => _setGuestCount(_plusOnes - 1)) : null,
            icon: const Icon(Icons.remove_circle_outline),
            tooltip: 'One fewer guest',
            visualDensity: VisualDensity.compact,
          ),
          Text('+$_plusOnes', style: tok.bodyStyle('sm', weight: 'bold')),
          IconButton(
            onPressed: _plusOnes < widget.plusOnesMax
                ? () => setState(() => _setGuestCount(_plusOnes + 1))
                : null,
            icon: const Icon(Icons.add_circle_outline),
            tooltip: 'One more guest',
            visualDensity: VisualDensity.compact,
          ),
        ],
      );
    }

    final required = _guestNamesRequired;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!required)
          Row(
            children: [
              Expanded(child: label),
              IconButton(
                onPressed: _plusOnes > 0 ? () => setState(() => _setGuestCount(_plusOnes - 1)) : null,
                icon: const Icon(Icons.remove_circle_outline),
                tooltip: 'One fewer guest',
                visualDensity: VisualDensity.compact,
              ),
              Text('+$_plusOnes', style: tok.bodyStyle('sm', weight: 'bold')),
              IconButton(
                onPressed: _plusOnes < widget.plusOnesMax
                    ? () => setState(() => _setGuestCount(_plusOnes + 1))
                    : null,
                icon: const Icon(Icons.add_circle_outline),
                tooltip: 'One more guest',
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        if (required) label,
        if (required && _guestNames.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: tok.space('xtight')),
            child: Text(
              'Everyone coming is named on this one – add them here.',
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ),
        SizedBox(height: tok.space('xtight')),
        for (int i = 0; i < _guestNames.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('xtight')),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: _guestNames[i],
                        maxLength: _guestNameMax,
                        // Rebuilds as they type: "required" follows the names
                        // for the seat count, and the email field below
                        // appears once there is a name to send it for.
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          isDense: true,
                          counterText: '',
                          hintText: required ? 'Their name' : 'Their name (optional)',
                          border: const OutlineInputBorder(),
                        ),
                        style: tok.bodyStyle('sm'),
                      ),
                      // UX-AUDIT-6 M1: an address makes them a guest of their
                      // own – the day-of message, the photos and the memory
                      // reach them, and no second seat is taken.
                      if (_guestNames[i].text.trim().isNotEmpty) ...[
                        SizedBox(height: tok.space('xtight')),
                        TextField(
                          key: ValueKey('guest-email-$i'),
                          controller: _emailFor(_guestNames[i]),
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'Their email, so they get the photos (optional)',
                            border: const OutlineInputBorder(),
                          ),
                          style: tok.bodyStyle('sm'),
                        ),
                      ],
                    ],
                  ),
                ),
                if (required)
                  IconButton(
                    onPressed: () {
                      final idx = i;
                      setState(() => _guestNames.removeAt(idx));
                    },
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove',
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ),
        if (required && _guestNames.length < widget.plusOnesMax)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _guestNames.add(TextEditingController())),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add someone'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          ),
      ],
    );
  }

  // ── a team (TOURNAMENT-AND-MONEY-RULINGS §1) ────────────────────────────
  //
  // On a team RSVP the answer IS the team: a name for it (optional – it reads
  // as its people, "Mia & Kit") and a field per teammate. The teammates hold
  // the seats, so the button never promises more than the names.
  Widget _teamStep(DesignTokens tok) {
    while (_guestNames.length < widget.teamSize - 1) {
      _guestNames.add(TextEditingController());
    }
    final mates = widget.teamSize - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Your team', style: tok.bodyStyle('sm', weight: 'semibold')),
        SizedBox(height: tok.space('xtight')),
        TextField(
          key: const ValueKey('rsvp-team-name'),
          controller: _teamName,
          maxLength: 40,
          decoration: const InputDecoration(
            isDense: true,
            counterText: '',
            hintText: 'Team name (optional)',
            border: OutlineInputBorder(),
          ),
          style: tok.bodyStyle('sm'),
        ),
        SizedBox(height: tok.space('xtight')),
        for (int i = 0; i < mates; i++)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('xtight')),
            child: TextField(
              key: ValueKey('rsvp-teammate-$i'),
              controller: _guestNames[i],
              maxLength: _guestNameMax,
              // Rebuilds as they type: the seats follow the names.
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: mates == 1 ? "Your teammate's name" : 'Teammate ${i + 1}',
                border: const OutlineInputBorder(),
              ),
              style: tok.bodyStyle('sm'),
            ),
          ),
        Text(
          mates == 1 ? 'You and your teammate are one team in the draw.' : 'You and your teammates are one team in the draw.',
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
      ],
    );
  }

  // ── the host's own questions (ASKS-PLAN §1) ─────────────────────────────
  //
  // The declaration arrives already normalized by the server, so this half
  // renders what it is given and never decides what is askable.

  /// Every live question, the host-set ones included – the host's list.
  List<Map<String, dynamic>> get _allQuestions {
    final raw = widget.asks['questions'];
    return raw is List
        ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
  }

  /// The questions put to the GUEST. One the host answers (a race number, a
  /// table) is never in their step – they see it on their answer line.
  List<Map<String, dynamic>> get _questions =>
      _allQuestions.where((q) => !_hostSet(q)).toList();

  static bool _hostSet(Map<String, dynamic> q) => '${q['answered_by'] ?? 'guest'}' == 'host';

  /// What a host set for this viewer that they see: "Race number · 142".
  List<Map<String, dynamic>> get _yours {
    final raw = widget.asks['yours'];
    return raw is List
        ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
  }

  Widget _yoursLines(DesignTokens tok) => Padding(
        padding: EdgeInsets.only(top: tok.space('tight')),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final y in _yours)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '${y['label']} · ', style: tok.bodyStyle('sm', color: tok.textMuted)),
                    TextSpan(text: '${y['value']}', style: tok.bodyStyle('sm', weight: 'semibold')),
                  ]),
                ),
              ),
          ],
        ),
      );

  bool get _asksQuestions => _questions.isNotEmpty;

  List<String> get _missingAnswers {
    final raw = widget.asks['missing'];
    return raw is List ? raw.map((e) => '$e').toList() : const <String>[];
  }

  void _syncAnswers() {
    if (_answersSynced) return;
    _answersSynced = true;
    final mine = widget.asks['mine'];
    _answers
      ..clear()
      ..addAll(mine is Map ? Map<String, dynamic>.from(mine) : const <String, dynamic>{});
    final party = _answers.remove('_party');
    _partyAnswers
      ..clear()
      ..addAll(party is List ? party.map((m) => m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{}) : const <Map<String, dynamic>>[]);

    for (final question in _questions) {
      if ('${question['kind']}' != 'text') continue;
      final key = '${question['key']}';
      final controller = _answerText.putIfAbsent(key, () => TextEditingController());
      controller.text = '${_answers[key] ?? ''}';
      for (var i = 0; i < _partyAnswers.length; i++) {
        _answerText.putIfAbsent(_slotTextKey(key, i + 1), () => TextEditingController()).text =
            '${_partyAnswers[i][key] ?? ''}';
      }
    }
    // F70 (Journey 62): a head the SAVED party no longer has takes its words
    // with it. Avery went from three to two, then back to three on the same
    // page, and the new third person's box held Sky's frayed cuff. Only the
    // server's answer clears them – a stepper moved and not saved keeps what
    // was typed.
    final kept = _partyAnswers.length;
    for (final e in _answerText.entries) {
      final hash = e.key.lastIndexOf('#');
      if (hash < 0) continue;
      final slot = int.tryParse(e.key.substring(hash + 1));
      if (slot != null && slot > kept) e.value.clear();
    }
  }

  /// What the guest has actually filled in. A blank text answer is no answer
  /// — never an empty string, which would read as "answered" on the desk.
  Map<String, dynamic> _answersDraft() {
    Map<String, dynamic> slotDraft(int slot, Iterable<Map<String, dynamic>> questions) {
      final answers = _slotAnswers(slot);
      final draft = <String, dynamic>{};
      for (final question in questions) {
        final key = '${question['key']}';
        if ('${question['kind']}' == 'text') {
          final typed = _answerText[_slotTextKey(key, slot)]?.text.trim() ?? '';
          if (typed.isNotEmpty) draft[key] = typed;
        } else if (answers.containsKey(key) && answers[key] != null) {
          draft[key] = answers[key];
        }
      }
      return draft;
    }

    final draft = slotDraft(0, _questions);
    final each = _questions.where((q) => q['each'] == true).toList();
    if (each.isNotEmpty && _partySize > 0) {
      draft['_party'] = [for (var slot = 1; slot <= _partySize; slot++) slotDraft(slot, each)];
    }
    return draft;
  }

  /// One question. The kinds are closed server-side, so this switch is total.
  Widget _askRow(DesignTokens tok, Map<String, dynamic> question, {int slot = 0}) {
    final key = '${question['key']}';
    final kind = '${question['kind']}';
    // A head of the party answers under its own name: "Joe – Main course".
    final label = slot == 0 ? '${question['label'] ?? key}' : '${_slotName(slot)} – ${question['label'] ?? key}';
    final required = question['required'] == true;
    final answers = _slotAnswers(slot);

    Widget field;
    switch (kind) {
      case 'choice':
        final options = question['options'] is List
            ? (question['options'] as List).map((o) => '$o').toList()
            : const <String>[];
        // A long option wraps inside its chip rather than being cut at the
        // edge: "Wild mushroom risotto (vegetar" at 390 (WALK-LOG Journeys
        // 37–38). The chip's own padding and tick take about 56.
        field = LayoutBuilder(builder: (context, box) => Wrap(
          spacing: tok.space('tight'),
          runSpacing: tok.space('xtight'),
          children: [
            for (final option in options)
              ChoiceChip(
                label: box.maxWidth.isFinite
                    ? ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: (box.maxWidth - 56).clamp(80.0, double.infinity)),
                        child: Text(option, softWrap: true),
                      )
                    : Text(option),
                selected: answers[key] == option,
                onSelected: (on) => setState(() {
                  // Tapping the chosen one clears it — the same gesture the
                  // travel chips use, so "I picked wrong" needs no undo.
                  if (on) {
                    answers[key] = option;
                  } else {
                    answers.remove(key);
                  }
                }),
              ),
          ],
        ));
        break;

      case 'yes_no':
        field = Wrap(
          spacing: tok.space('tight'),
          children: [
            for (final yes in const [true, false])
              ChoiceChip(
                label: Text(yes ? 'Yes' : 'No'),
                selected: answers[key] == yes,
                onSelected: (on) => setState(() {
                  if (on) {
                    answers[key] = yes;
                  } else {
                    answers.remove(key);
                  }
                }),
              ),
          ],
        );
        break;

      case 'number':
        final max = question['max'] is int ? question['max'] as int : 99;
        final current = answers[key] is int ? answers[key] as int : 0;
        field = Row(
          children: [
            IconButton(
              onPressed: current > 0 ? () => setState(() => answers[key] = current - 1) : null,
              icon: const Icon(Icons.remove_circle_outline),
              tooltip: 'One fewer',
              visualDensity: VisualDensity.compact,
            ),
            Text('$current', style: tok.bodyStyle('sm', weight: 'bold')),
            IconButton(
              onPressed: current < max ? () => setState(() => answers[key] = current + 1) : null,
              icon: const Icon(Icons.add_circle_outline),
              tooltip: 'One more',
              visualDensity: VisualDensity.compact,
            ),
          ],
        );
        break;

      default:
        field = TextField(
          controller: _answerText.putIfAbsent(_slotTextKey(key, slot), () => TextEditingController()),
          maxLength: 120,
          decoration: const InputDecoration(
            isDense: true,
            counterText: '',
            border: OutlineInputBorder(),
          ),
          style: tok.bodyStyle('sm'),
        );
    }

    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Flexible(child: Text(label, style: tok.bodyStyle('sm', weight: 'semibold'))),
              if (!required) ...[
                SizedBox(width: tok.space('xtight')),
                Text('optional', style: tok.bodyStyle('xs', color: tok.textMuted)),
              ],
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          field,
        ],
      ),
    );
  }

  /// The questions inside the Going step — asked once, with the RSVP, so
  /// saying yes and answering them is one motion rather than two.
  Widget _asksStep(DesignTokens tok) {
    if (!_asksQuestions) return const SizedBox.shrink();
    _syncAnswers();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(height: tok.space('tight')),
        Divider(height: 1, color: tok.border),
        for (final question in _questions) ...[
          _askRow(tok, question),
          if (question['each'] == true)
            for (var slot = 1; slot <= _partySize; slot++) _askRow(tok, question, slot: slot),
        ],
        SizedBox(height: tok.space('tight')),
        Text('Only the hosts see your answers.', style: tok.bodyStyle('xs', color: tok.textMuted)),
      ],
    );
  }

  /// The catch-up card. Someone who said yes last week should not have to
  /// re-answer the RSVP to answer a question the host added yesterday, so
  /// this writes `answers` and nothing else.
  Widget _answerPrompt(DesignTokens tok) {
    final missing = _missingAnswers;
    if (!_asksQuestions || missing.isEmpty) return const SizedBox.shrink();
    _syncAnswers();

    if (!_answerOnlyOpen) {
      final label = missing.length == 1
          ? 'The host asked one more thing'
          : 'The host asked ${missing.length} more things';

      return Padding(
        padding: EdgeInsets.only(top: tok.space('tight')),
        child: Row(
          children: [
            Icon(Icons.help_outline, size: 16, color: tok.textMuted),
            SizedBox(width: tok.space('xtight')),
            Expanded(child: Text(label, style: tok.bodyStyle('xs', color: tok.textMuted))),
            TextButton(
              onPressed: () => setState(() => _answerOnlyOpen = true),
              child: const Text('Answer'),
            ),
          ],
        ),
      );
    }

    // Only what they still owe — re-showing answered questions here would
    // read as "we lost your answer".
    final outstanding = _questions.where((q) => missing.contains('${q['key']}')).toList();

    return Container(
      margin: EdgeInsets.only(top: tok.space('tight')),
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final question in outstanding) ...[
            _askRow(tok, question),
            // WALKS-37-40-PLAN §2: and once for everyone they bring – the
            // server keeps it missing until Joe's main is in too.
            if (question['each'] == true)
              for (var slot = 1; slot <= _partySize; slot++) _askRow(tok, question, slot: slot),
          ],
          SizedBox(height: tok.space('tight')),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    widget.onAnswerQuestions(_answersDraft());
                    setState(() => _answerOnlyOpen = false);
                  },
                  child: const Text('Save'),
                ),
              ),
              SizedBox(width: tok.space('tight')),
              TextButton(
                onPressed: () => setState(() => _answerOnlyOpen = false),
                child: const Text('Later'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The host's read: one line per question — how it is going, and who said
  /// what. The server sends `lines`, `tally` and `people` to hosts only.
  Widget _asksList(DesignTokens tok) {
    if (_allQuestions.isEmpty) return const SizedBox.shrink();

    final lines = widget.asks['lines'] is Map
        ? Map<String, dynamic>.from(widget.asks['lines'] as Map)
        : const <String, dynamic>{};
    final tally = widget.asks['tally'] is Map
        ? Map<String, dynamic>.from(widget.asks['tally'] as Map)
        : const <String, dynamic>{};
    if (lines.isEmpty && tally.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: tok.space('snug')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('WHAT YOU ASKED', style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted)),
          for (final question in _allQuestions) ...[
            InkWell(
              onTap: () => setState(() =>
                  _asksOpen = _asksOpen == '${question['key']}' ? '' : '${question['key']}'),
              child: Padding(
                padding: EdgeInsets.only(top: tok.space('xtight')),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text('${question['label'] ?? question['key']}',
                          style: tok.bodyStyle('xs', weight: 'semibold')),
                    ),
                    SizedBox(width: tok.space('tight')),
                    Flexible(
                      child: Text(
                        _askSummary(question, lines, tally),
                        style: tok.bodyStyle('xs', color: tok.textMuted),
                        textAlign: TextAlign.right,
                      ),
                    ),
                    Icon(
                      _asksOpen == '${question['key']}' ? Icons.expand_less : Icons.expand_more,
                      size: 14,
                      color: tok.textMuted,
                    ),
                  ],
                ),
              ),
            ),
            if (_asksOpen == '${question['key']}') _askPeople(tok, question),
          ],
        ],
      ),
    );
  }

  /// Who said what, who still owes — and, for a host, a way to answer for
  /// them. Hosts only: the server sends `people` to nobody else.
  ///
  /// It used to work out "still to answer" by matching the NAMES in `people`
  /// against the RSVP lists, which made two guests called Sam one person and
  /// carried no member key, so answering FOR somebody was unreachable from
  /// here. `people` now carries everyone coming, each with their key, so the
  /// list is exact and every row is actionable.
  Widget _askPeople(DesignTokens tok, Map<String, dynamic> question) {
    final key = '${question['key']}';
    final raw = widget.asks['people'];
    final members = raw is List
        ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    // WALKS-37-40-PLAN §2: a question every person in the party answers lists
    // the people a guest brings under them – "Joe (with Marta) · Risotto",
    // the place cards in one list. They carry no member key, so nobody
    // answers for them from here: the guest who brought them does.
    final people = question['each'] == true
        ? <Map<String, dynamic>>[
            for (final m in members) ...[
              m,
              for (final p in (m['party'] is List ? m['party'] as List : const []).whereType<Map>())
                <String, dynamic>{
                  'name': '${p['name'] ?? 'Guest'} (with ${m['name'] ?? 'Guest'})',
                  'answers': p['answers'] is Map ? Map<String, dynamic>.from(p['answers'] as Map) : const <String, dynamic>{},
                },
            ],
          ]
        : members;

    final answered = people.where((p) => _askAnswerOf(p, key) != null).toList();
    final owing = people.where((p) => _askAnswerOf(p, key) == null).toList();
    final hostSet = _hostSet(question);
    final showAll = _asksAllOpen == key;
    final shown = showAll || owing.length <= _kAskOwingCap
        ? owing
        : owing.sublist(0, _kAskOwingCap);

    return Padding(
      padding: EdgeInsets.only(left: tok.space('snug'), top: 2, bottom: tok.space('xtight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (people.isEmpty)
            Text('Nobody is coming yet',
                style: tok.bodyStyle('xs', color: tok.textMuted)),
          if (hostSet)
            Text(
              question['private'] == true
                  ? 'You fill this in – only hosts see it'
                  : 'You fill this in – each guest sees their own',
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          if (people.isNotEmpty && answered.isEmpty && !hostSet)
            Text('Nobody has answered this one yet',
                style: tok.bodyStyle('xs', color: tok.textMuted)),
          if (hostSet && '${question['kind']}' == 'number' && owing.isNotEmpty && widget.isHost && widget.onNumberInOrder != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => widget.onNumberInOrder!(key),
                icon: const Icon(Icons.format_list_numbered, size: 16),
                label: Text('Number everyone in order', style: tok.bodyStyle('xs', color: tok.accentInk)),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
          for (final person in answered) _askPersonRow(tok, question, person),
          if (shown.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: answered.isEmpty ? 0 : 4),
              child: Text(hostSet ? 'STILL TO FILL IN' : 'STILL TO ANSWER',
                  style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted)),
            ),
          for (final person in shown) _askPersonRow(tok, question, person),
          if (owing.length > _kAskOwingCap)
            TextButton(
              onPressed: () => setState(() => _asksAllOpen = showAll ? '' : key),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                showAll ? 'Show fewer' : 'Show all ${owing.length}',
                style: tok.bodyStyle('xs', color: tok.accentInk),
              ),
            ),
        ],
      ),
    );
  }

  /// One person's line for one question. A host taps it to answer on their
  /// behalf — the deposit taken in cash, the size someone texted. Everyone
  /// else just reads it.
  Widget _askPersonRow(
    DesignTokens tok,
    Map<String, dynamic> question,
    Map<String, dynamic> person,
  ) {
    final key = '${question['key']}';
    final memberKey = '${person['key'] ?? ''}';
    final name = '${person['name'] ?? 'Guest'}';
    final shown = _askAnswerOf(person, key);
    final token = '$key|$memberKey';
    final editing = _askEditing == token;
    final editable = widget.isHost && memberKey.isNotEmpty;

    final line = Row(
      children: [
        Expanded(
          child: Text(
            shown == null ? name : '$name · $shown',
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
        ),
        if (editable)
          Icon(editing ? Icons.close : Icons.edit_outlined, size: 12, color: tok.textMuted),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        editable
            ? InkWell(
                onTap: () => _openAskEditor(token, question, person),
                child: Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: line),
              )
            : Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: line),
        if (editing) _askEditor(tok, question, memberKey),
      ],
    );
  }

  void _openAskEditor(
    String token,
    Map<String, dynamic> question,
    Map<String, dynamic> person,
  ) {
    final closing = _askEditing == token;
    // Seed the field with what is stored (the RAW value, not the "Yes"/"3"
    // the list prints) so an edit starts from the answer rather than blank.
    final raw = person['raw'];
    final current = raw is Map ? raw['${question['key']}'] : null;
    _askEdit.text = closing || current == null ? '' : '$current';
    setState(() => _askEditing = closing ? '' : token);
  }

  /// The control for ONE answer, chosen by the question's kind — the same
  /// closed four the guest's own step uses, so a host is never offered a shape
  /// the platform cannot store.
  Widget _askEditor(DesignTokens tok, Map<String, dynamic> question, String memberKey) {
    final kind = '${question['kind'] ?? 'text'}';

    void send(dynamic value) {
      widget.onAnswerQuestionsFor(memberKey, {'${question['key']}': value});
      setState(() => _askEditing = '');
    }

    Widget chips(List<dynamic> options, List<dynamic> values) => Wrap(
          spacing: tok.space('xtight'),
          runSpacing: tok.space('xtight'),
          children: [
            for (var i = 0; i < options.length; i++)
              ActionChip(
                label: Text('${options[i]}', style: tok.bodyStyle('xs')),
                onPressed: () => send(values[i]),
                visualDensity: VisualDensity.compact,
              ),
          ],
        );

    Widget field(TextInputType type) => Row(
          children: [
            Expanded(
              child: TextField(
                controller: _askEdit,
                keyboardType: type,
                style: tok.bodyStyle('xs'),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Their answer',
                  hintStyle: tok.bodyStyle('xs', color: tok.textMuted),
                ),
                onSubmitted: (v) => send(_askValue(kind, v)),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.check, size: 16),
              tooltip: 'Save',
              visualDensity: VisualDensity.compact,
              onPressed: () => send(_askValue(kind, _askEdit.text)),
            ),
          ],
        );

    late final Widget control;
    switch (kind) {
      case 'choice':
        final options = question['options'] is List ? question['options'] as List : const [];
        control = chips(options, options);
        break;
      case 'yes_no':
        control = chips(const ['Yes', 'No'], const [true, false]);
        break;
      case 'number':
        control = field(const TextInputType.numberWithOptions(decimal: false));
        break;
      default:
        control = field(TextInputType.text);
    }

    return Padding(
      padding: EdgeInsets.only(left: tok.space('tight'), bottom: tok.space('xtight')),
      child: control,
    );
  }

  /// Coerce what a host typed to the kind's own shape. The server coerces
  /// again against the declaration — this is so the optimistic row reads right.
  dynamic _askValue(String kind, String text) {
    final trimmed = text.trim();
    if (kind != 'number') return trimmed;
    return int.tryParse(trimmed) ?? num.tryParse(trimmed) ?? trimmed;
  }

  /// This person's printable answer to one question, or null when they owe it.
  String? _askAnswerOf(Map<String, dynamic> person, String key) {
    final answers = person['answers'];
    final value = answers is Map ? answers[key] : null;
    if (value == null) return null;
    final text = '$value';
    return text.isEmpty ? null : text;
  }

  String _askSummary(
    Map<String, dynamic> question,
    Map<String, dynamic> lines,
    Map<String, dynamic> tally,
  ) {
    final key = '${question['key']}';
    final counts = tally[key] is Map ? Map<String, dynamic>.from(tally[key] as Map) : const <String, dynamic>{};
    final answered = _int(counts['answered']);
    final of = _int(counts['of']);
    final line = lines[key];

    if (answered == 0) return of == 0 ? 'Nobody coming yet' : 'None of $of yet';
    final tail = answered < of ? ' · $answered of $of' : '';
    return '${line ?? '$answered answered'}$tail';
  }

  /// The guest's own travel answer, for their "You: ..." line.
  String get _myTransportText {
    if (!_asksTransport) return '';
    final mine = widget.transport['mine'];
    if (mine is! Map) return '';
    final mode = '${mine['mode'] ?? ''}';
    final seats = _int(mine['seats']);
    switch (mode) {
      case 'driving':
        return seats > 0 ? 'driving, $seats spare' : 'driving';
      case 'need_ride':
        return 'needs a ride';
      case 'own_way':
        return 'own way';
      default:
        return '';
    }
  }

  // Somebody coming (or maybe coming) and confirmed, on an event whose host
  // checks people in. A declined or waiting answer has nothing to show at a
  // door; a "can't" has no reason to.
  // WALK 2026-10-09 F06: and never on an event that is called off – a door
  // code under the call-off line reads as "come anyway".
  bool get _showsCheckIn =>
      widget.checkIn['on'] == true &&
      widget.onShowCheckIn != null &&
      widget.closedReason != 'cancelled' &&
      (_myStatus == 'going' || _myStatus == 'maybe') &&
      _myApproval != 'pending' &&
      _myApproval != 'declined';

  // THE CODE, ONE TAP AWAY. Not drawn inline: a QR on the page is a QR in
  // every screenshot of the page, and the door is the only place it is for.
  Widget _checkInLine(DesignTokens tok) {
    final here = '${widget.checkIn['checked_in_at'] ?? ''}'.isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: Row(
        children: [
          Icon(here ? Icons.check_circle : Icons.qr_code_2, size: 18, color: here ? tok.accentInk : tok.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              here ? "You're checked in" : 'Your check-in code for the door',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('xs', color: here ? tok.text : tok.textMuted),
            ),
          ),
          TextButton(
            onPressed: widget.onShowCheckIn,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: Text(here ? 'View' : 'Show code'),
          ),
        ],
      ),
    );
  }

  // UX-AUDIT-3 M6: "EVERY WEEK". A standing yes carries into each new round
  // as going; "Can't" for one round is that round's answer, and next round
  // they are in again. The switch is the whole control.
  //
  // UX-AUDIT-7 H3: AND THE VERSION THAT ASKS. After a run of rounds in which
  // they never once opened the event, the platform stops writing their Going –
  // because a carried yes was the platform asserting a fact it had no evidence
  // for, and on a capped event it held a seat ahead of people who answered for
  // themselves. Nothing has been removed: they are still a regular, still in
  // their place in line, and one tap starts it again. So this is a QUESTION
  // with a button, never a switch that reads as already off.
  Widget _everyLine(DesignTokens tok) {
    if (widget.everyDormant) return _everyDormantLine(tok);

    final on = widget.every;
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      // WALK 2026-10-09 F08: one control to a screen reader – the switch
      // carries its words, not a bare "switch, off".
      child: MergeSemantics(
        child: Row(
          children: [
            Icon(Icons.repeat, size: 16, color: on ? tok.accentInk : tok.textMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.everyLabel, style: tok.bodyStyle('sm', color: tok.text)),
                  Text(
                    on
                        ? "You're in for each one – say Can't for any you'll miss."
                        : 'Say yes to every one at once.',
                    style: tok.bodyStyle('xs', color: tok.textMuted),
                  ),
                ],
              ),
            ),
            Switch.adaptive(
              value: on,
              onChanged: (v) => widget.onEvery?.call(v),
            ),
          ],
        ),
      ),
    );
  }

  Widget _everyDormantLine(DesignTokens tok) {
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: Row(
        children: [
          Icon(Icons.pause_circle_outline, size: 16, color: tok.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Still on for ${widget.everyLabel.toLowerCase()}?',
                  key: const ValueKey('rsvp-every-dormant'),
                  style: tok.bodyStyle('sm', color: tok.text),
                ),
                Text(
                  "We've stopped answering for you until you say – you're still on the list.",
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => widget.onEvery?.call(true),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text("I'm in"),
          ),
        ],
      ),
    );
  }

  // UX-AUDIT-2 M5: A PRIVATE LINE TO THE HOSTS. The going step asked
  // "anything else the host should know?" and nothing ever delivered it; the
  // only other voice a guest had was the public chat. One quiet line, and it
  // says when the host has answered.
  Widget _hostLine(DesignTokens tok) {
    final replied = widget.hostThread?['host_replied'] == true;
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: InkWell(
        onTap: widget.onMessageHost,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Icon(replied ? Icons.mark_chat_unread_outlined : Icons.chat_bubble_outline,
                  size: 16, color: replied ? tok.accentInk : tok.textMuted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // Only a guest starts a line (MESSAGES-PLAN), so the host's
                  // newest word is always an answer.
                  replied ? 'The host answered you – read it' : 'Message the host',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('xs', color: replied ? tok.text : tok.textMuted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mineLine(DesignTokens tok, {bool closed = false}) {
    final label = _labels[_myStatus] ?? _myStatus;
    final plus = _int(widget.mine?['plus_ones']);
    final note = '${widget.mine?['note'] ?? ''}';
    final myNeeds = _myNeeds;
    final needsText = myNeeds == null || myNeeds['source'] != 'event'
        ? ''
        : [...((myNeeds['dietary'] as List?) ?? const []), ...((myNeeds['access'] as List?) ?? const [])]
            .map((k) => _needLabel('$k'))
            .join(', ');
    final daysText = _myDaysText;
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      // RENDER-PLAN part 2: the words take the room and the controls drop
      // under them when a narrow device at a large text size cannot hold
      // both – "You: Going" beside Edit and Remove ran 26px off a 320px card
      // at 3.1x.
      child: _besideOrUnder(
        tok,
        lead: Text(
          "You: $label${plus > 0 ? ' +$plus' : ''}${daysText.isNotEmpty ? ' · $daysText' : ''}${needsText.isNotEmpty ? ' · $needsText' : ''}${_myTransportText.isNotEmpty ? ' · ${_myTransportText}' : ''}${note.isNotEmpty ? ' · $note' : ''}",
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
        trailing: [
          if (widget.onAddToCalendar != null && (_myStatus == 'going' || _myStatus == 'maybe'))
            IconButton(
              tooltip: 'Add to calendar',
              onPressed: widget.onAddToCalendar,
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.event_available, size: 18, color: tok.accentInk),
            ),
          if (_myStatus == 'going' && !closed)
            TextButton(
              onPressed: () {
                _syncNeeds();
                _syncDays();
                setState(() => _goingStep = true);
                _showGoingStep();
              },
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('Edit'),
            ),
          // After close, a guest can still say they are not coming – the one
          // change that frees a seat instead of taking one.
          if (closed && _myStatus != 'no')
            TextButton(
              onPressed: () => widget.onAnswer('no', 0, '', null, false, null, 0, false, null, null, null, null, null, null),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text("Can't make it"),
            )
          else if (!closed)
            TextButton(
              onPressed: () => widget.onAnswer('clear', 0, '', null, false, null, 0, false, null, null, null, null, null, null),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('Remove'),
            ),
        ],
      ),
    );
  }

  /// MULTIDAY-PLAN §4: the days they picked, for their own line – "Fri 2,
  /// Sun 4" – and nothing when they are coming for the whole event.
  String get _myDaysText {
    if (!_asksDays || _myStatus != 'going') return '';
    final mine = widget.days['mine'];
    if (mine is! List) return '';
    final picked = mine.map(_int).toSet();
    if (picked.isEmpty || picked.length >= _dayList.length) return '';
    return [
      for (final d in _dayList)
        if (picked.contains(_int(d['n']))) '${d['label'] ?? ''}',
    ].join(', ');
  }

  // ── which days (MULTIDAY-PLAN §4) ───────────────────────────────────────

  /// "Which days?" – a chip per day of an event that runs several, all on by
  /// default (the default is one answer for the whole event), in the Going
  /// step, so the pick rides the answer. Somebody already going changes it
  /// through their own line's Edit, which reopens this step with their pick.
  /// The heading is the server's (the host's `days_label`, else "Which
  /// days?"), and a Wrap so the chips take as many lines as a narrow device
  /// at a large text size needs.
  Widget _daysStep(DesignTokens tok) {
    if (!_asksDays) return const SizedBox.shrink();
    final label = '${widget.days['label'] ?? ''}'.trim();
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label.isEmpty ? 'Which days?' : label, style: tok.bodyStyle('sm', weight: 'semibold')),
          SizedBox(height: tok.space('xtight')),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final d in _dayList)
                if (_fullForMe(_int(d['n'])))
                  // §A2: a full day is a place in line, never a seat.
                  FilterChip(
                    key: ValueKey('rsvp-day-full-${d['n']}'),
                    label: Text(
                      _waitDays.contains(_int(d['n'])) ? '${d['label'] ?? ''} · wait for a spot' : '${d['label'] ?? ''} · full',
                      style: tok.bodyStyle('xs'),
                    ),
                    visualDensity: VisualDensity.compact,
                    selected: _waitDays.contains(_int(d['n'])),
                    onSelected: widget.onWaitForDays == null
                        ? null
                        : (on) => setState(() {
                              if (on) {
                                _waitDays.add(_int(d['n']));
                              } else {
                                _waitDays.remove(_int(d['n']));
                              }
                            }),
                  )
                else
                  FilterChip(
                    label: Text(
                      d['left'] is num && (d['left'] as num) <= 5 && !_heldDays.contains(_int(d['n']))
                          ? '${d['label'] ?? ''} · ${d['left']} left'
                          : '${d['label'] ?? ''}',
                      style: tok.bodyStyle('xs'),
                    ),
                    visualDensity: VisualDensity.compact,
                    selected: _days.contains(_int(d['n'])),
                    onSelected: (on) => _toggleDay(_int(d['n']), on),
                  ),
            ],
          ),
          if (_waitDays.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              "You'll go on the waitlist for ${_dayLabels(_waitDays)} – you hear the moment a spot opens.",
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  void _toggleDay(int n, bool on) {
    // The last day cannot come off: coming on none of the days is a "no",
    // and the Can't button already says that – unless they are waiting for a
    // full day instead (§A2), which is a place in line and not a seat.
    if (!on && _days.length <= 1 && _waitDays.isEmpty) return;
    setState(() {
      if (on) {
        _days.add(n);
      } else {
        _days.remove(n);
      }
    });
  }

  /// Who is there each day, as counts, for everyone ("12 on Fri 3 · 9 on
  /// Sun 5" – the server leaves it out when every day is the same). Hosts
  /// also get the guests who picked only some days; the server has already
  /// emptied that list for anyone else.
  Widget _daysCounts(DesignTokens tok) {
    if (!_asksDays) return const SizedBox.shrink();
    final line = '${widget.days['line'] ?? ''}';
    final people = widget.isHost && widget.days['people'] is List
        ? (widget.days['people'] as List).whereType<Map>().toList()
        : const <Map>[];
    if (line.isEmpty && people.isEmpty) return const SizedBox.shrink();
    final muted = tok.bodyStyle('xs', color: tok.textMuted);
    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (line.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.date_range_outlined, size: 14, color: tok.textMuted),
                SizedBox(width: tok.space('xtight')),
                Expanded(child: Text(line, style: muted)),
              ],
            ),
          for (final p in people.take(8)) Text('${p['name'] ?? 'Guest'} – ${p['labels'] ?? ''}', style: muted),
          if (people.length > 8) Text('+${people.length - 8} more', style: muted),
        ],
      ),
    );
  }

  /// THE COUNTS A HOST PUBLISHED (`show_tally`): "Where do you want to
  /// sleep? A real bed 2 · Couch or air mattress is fine 1". Walk, Journey 34
  /// (Oct 3 2026): the switch was on and the page showed nothing – the count
  /// reached the page only through a list the model had to bind, which a
  /// host working by hand never has. The server sends a tally to a guest for
  /// these questions only, and never who said what.
  Widget _publishedCounts(DesignTokens tok) {
    final tally = widget.asks['tally'] is Map
        ? Map<String, dynamic>.from(widget.asks['tally'] as Map)
        : const <String, dynamic>{};
    if (tally.isEmpty) return const SizedBox.shrink();
    final muted = tok.bodyStyle('xs', color: tok.textMuted);
    final rows = <Widget>[];
    for (final q in _allQuestions) {
      if (q['show_tally'] != true) continue;
      final t = tally['${q['key']}'];
      if (t is! Map || _int(t['answered']) == 0) continue;
      final String counts;
      if (t['total'] != null) {
        counts = '${t['total']} in all';
      } else {
        final breakdown = t['breakdown'] is List ? (t['breakdown'] as List).whereType<Map>() : const <Map>[];
        counts = breakdown.map((b) => '${b['label'] ?? b['value']} ${_int(b['count'])}').join(' · ');
      }
      if (counts.isEmpty) continue;
      rows.add(Text.rich(
        TextSpan(children: [
          TextSpan(text: '${q['label'] ?? q['key']}  ', style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted)),
          TextSpan(text: counts),
        ]),
        style: muted,
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: rows),
    );
  }

  // ── transport (PHASE-PLAN §2) ───────────────────────────────────────────

  /// One more question on the Going step, and only when the page asked for
  /// it: how are you getting there. Driving opens a spare-seats stepper —
  /// that number is the whole reason the platform can match a lift to a
  /// rider without anyone building a rides list.
  Widget _transportStep(DesignTokens tok) {
    if (!_asksTransport) return const SizedBox.shrink();
    final vocab = _transportVocab;
    if (vocab.isEmpty) return const SizedBox.shrink();
    final seatsMax = _int(widget.transport['seats_max']) == 0
        ? 8
        : _int(widget.transport['seats_max']);

    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'How are you getting there?',
            style: tok.bodyStyle('sm', weight: 'semibold'),
          ),
          SizedBox(height: tok.space('xtight')),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final it in vocab)
                ChoiceChip(
                  label: Text('${it['label']}', style: tok.bodyStyle('xs')),
                  visualDensity: VisualDensity.compact,
                  selected: _transport == '${it['key']}',
                  onSelected: (on) => setState(() {
                    // Tapping the selected chip clears it — the question is
                    // optional and a guest must be able to un-answer it.
                    _transport = on ? '${it['key']}' : '';
                    if (_transport != 'driving') _seats = 0;
                  }),
                ),
            ],
          ),
          if (_transport == 'driving')
            Padding(
              padding: EdgeInsets.only(top: tok.space('xtight')),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Any spare seats?',
                      style: tok.bodyStyle('sm'),
                    ),
                  ),
                  IconButton(
                    onPressed: _seats > 0 ? () => setState(() => _seats--) : null,
                    icon: const Icon(Icons.remove_circle_outline),
                    tooltip: 'One fewer seat',
                    visualDensity: VisualDensity.compact,
                  ),
                  Text('$_seats', style: tok.bodyStyle('sm', weight: 'bold')),
                  IconButton(
                    onPressed: _seats < seatsMax ? () => setState(() => _seats++) : null,
                    icon: const Icon(Icons.add_circle_outline),
                    tooltip: 'One more seat',
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
          if (_transport == 'need_ride' && _int(widget.transport['seats']) > 0)
            Padding(
              padding: EdgeInsets.only(top: tok.space('xtight')),
              child: Text(
                // WALK-LOG Journey 31: "the host can put you together" promised a
                // pairing nobody can make. The drivers who share their name are
                // on the event; sharing yours below lets them see you.
                '${_int(widget.transport['seats'])} spare seat${_int(widget.transport['seats']) == 1 ? '' : 's'} going – share your name below and a driver can see you need one.',
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ),
          if (_matchableTransport) _shareStep(tok),
        ],
      ),
    );
  }

  /// P2P-PLAN §2: the consent question, and the only thing that ever turns
  /// sharing on. Off by default and asked only of an answer that could be
  /// matched — needing a lift is a thing some people are happy to say out
  /// loud to the group and some are not, and that is theirs to decide. The
  /// host's own list is unaffected either way: they are running the event and
  /// have always been able to see who asked for what.
  Widget _shareStep(DesignTokens tok) {
    final offering = _transport == 'driving';
    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  offering
                      ? 'Let people who need a lift see my name'
                      : 'Let people with a spare seat see my name',
                  style: tok.bodyStyle('sm'),
                ),
                Text(
                  offering
                      ? 'Only guests who said they need a ride – the host sees this either way.'
                      : 'Only guests who said they have a spare seat – the host sees this either way.',
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
              ],
            ),
          ),
          Switch(
            value: _shareTransport,
            onChanged: (v) => setState(() => _shareTransport = v),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ],
      ),
    );
  }

  /// The one-line summary under the block: what the group's travel looks
  /// like. Counts only — who needs a lift is the host's list.
  Widget _transportLine(DesignTokens tok) {
    if (!_asksTransport) return const SizedBox.shrink();
    final line = '${widget.transport['line'] ?? ''}';
    if (line.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Row(
        children: [
          Icon(Icons.directions_car_outlined, size: 14, color: tok.textMuted),
          SizedBox(width: tok.space('xtight')),
          Expanded(
            child: Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  /// Hosts: who is driving with room and who needs a lift, under the line.
  /// Names, so the host can put two people together — nothing here assigns
  /// anyone to anyone, which is deliberate.
  Widget _transportList(DesignTokens tok) {
    if (!_asksTransport) return const SizedBox.shrink();
    final people = widget.transport['people'];
    final rows = people is List
        ? people.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    final relevant = rows
        .where((r) => '${r['mode']}' == 'need_ride' || ('${r['mode']}' == 'driving' && _int(r['seats']) > 0))
        .toList();
    if (relevant.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final r in relevant)
            Padding(
              padding: EdgeInsets.only(left: tok.space('snug'), top: 2),
              child: Text(
                '${r['mode']}' == 'driving'
                    ? "${r['name']} · driving, ${_int(r['seats'])} spare"
                    : "${r['name']} · needs a ride",
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ),
        ],
      ),
    );
  }

  /// P2P-PLAN §2: guests — who else is sorting the opposite half of a lift.
  /// Every row here cleared three gates on the SERVER before it was sent:
  /// both people turned sharing on, the modes complement (a rider sees
  /// drivers with room and a driver with room sees riders), and never
  /// yourself. Nothing is assigned to anyone; this hands over a name, and
  /// the arranging is theirs.
  Widget _transportPeers(DesignTokens tok) {
    if (!_asksTransport) return const SizedBox.shrink();
    final mine = widget.transport['mine'];
    final myMode = mine is Map ? '${mine['mode'] ?? ''}' : '';
    final mySeats = mine is Map ? _int(mine['seats']) : 0;
    final matchable = myMode == 'need_ride' || (myMode == 'driving' && mySeats > 0);
    if (!matchable) return const SizedBox.shrink();

    // Not shared: say what the switch would do rather than showing nothing,
    // because an empty space is how a feature stays undiscovered. No names
    // and no counts – saying "2 people could help" to somebody who has not
    // agreed to be named themselves is the leak this pass exists to close.
    if (!(mine is Map && mine['shared'] == true)) {
      return Padding(
        padding: EdgeInsets.only(top: tok.space('xtight')),
        child: Text(
          myMode == 'driving'
              ? 'Edit your answer to let people who need a lift see your name.'
              : 'Edit your answer to let people with a spare seat see your name.',
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
      );
    }

    final peers = widget.transport['peers'];
    final rows = peers is List
        ? peers.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    if (rows.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: tok.space('xtight')),
        child: Text(
          myMode == 'driving'
              ? 'Nobody has asked for a lift yet – you will see them here.'
              : 'No spare seats going yet – you will see them here.',
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(top: tok.space('xtight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            myMode == 'driving' ? 'Could use a lift' : 'Has a spare seat',
            style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted),
          ),
          for (final r in rows)
            Padding(
              padding: EdgeInsets.only(left: tok.space('snug'), top: 2),
              child: Text(
                '${r['mode']}' == 'driving'
                    ? "${r['name']} · ${_int(r['seats'])} spare"
                    : "${r['name']}",
                style: tok.bodyStyle('xs', color: tok.textMuted),
              ),
            ),
        ],
      ),
    );
  }

  // ── needs (CARE-PLAN §1) ────────────────────────────────────────────────

  /// The step's needs row: dietary chips, an "Access needs" reveal, and the
  /// remember toggle. Prefilled from the profile; the copy says who sees it.
  Widget _needsStep(DesignTokens tok) {
    final dietary = _vocab('dietary');
    final access = _vocab('access');
    if (dietary.isEmpty && access.isEmpty) return const SizedBox.shrink();
    final fromProfile = _myNeeds?['source'] == 'profile';
    final remember = _remember ?? widget.isAccount;

    Widget chips(List<Map<String, dynamic>> items, Set<String> picked) => Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final it in items)
              FilterChip(
                label: Text('${it['label']}', style: tok.bodyStyle('xs')),
                selected: picked.contains('${it['key']}'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: (on) => setState(() {
                  if (on) {
                    picked.add('${it['key']}');
                  } else {
                    picked.remove('${it['key']}');
                  }
                }),
              ),
          ],
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(top: tok.space('tight'), bottom: tok.space('xtight')),
          child: Row(
            children: [
              Expanded(
                child: Text('Anything the host should know?', style: tok.bodyStyle('sm', weight: 'semibold')),
              ),
              if (fromProfile)
                Text('from your profile', style: tok.bodyStyle('xs', color: tok.textMuted)),
            ],
          ),
        ),
        chips(dietary, _dietary),
        if (access.isNotEmpty) ...[
          if (!_accessOpen)
            TextButton(
              onPressed: () => setState(() => _accessOpen = true),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
              child: Text('+ Access needs', style: tok.bodyStyle('xs', color: tok.accentInk)),
            )
          else ...[
            Padding(
              padding: EdgeInsets.only(top: tok.space('tight'), bottom: tok.space('xtight')),
              child: Text('Access', style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted)),
            ),
            chips(access, _access),
          ],
        ],
        SizedBox(height: tok.space('xtight')),
        // The sentence on its own line, the switch's label on its own: side
        // by side in one muted style, a narrow card wrapped them into one
        // line – "It never appears on the Remember guest list" (walk, Sep 22).
        Text(
          'Only the hosts see this. It never appears on the guest list.',
          style: tok.bodyStyle('xs', color: tok.textMuted),
        ),
        // ACCOUNTS ONLY, and saying what it keeps. It writes these needs to
        // the profile, which prefills the next event's step. For a link guest
        // it could only write this event's guest record – which this answer
        // already carries – so the switch did nothing they could see, under a
        // one-word label that did not say what it remembered (walk, Sep 22).
        if (widget.isAccount)
          Row(
            children: [
              Expanded(
                child: Text('Use these for my next events', style: tok.bodyStyle('xs', color: tok.textMuted)),
              ),
              Switch(
                value: remember,
                onChanged: (v) => setState(() => _remember = v),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ],
          ),
        SizedBox(height: tok.space('xtight')),
      ],
    );
  }

  /// Hosts: who needs what, under who's going. Counts first; the names
  /// behind them on tap (the server ships people to hosts only).
  Widget _needsList(DesignTokens tok) {
    final summary = '${widget.needs['summary'] ?? ''}';
    final people = widget.needs['people'];
    final rows = people is List ? people.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const <Map<String, dynamic>>[];
    if (summary.isEmpty || rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _needsOpen = !_needsOpen),
            child: Row(
              children: [
                Icon(Icons.restaurant_outlined, size: 14, color: tok.textMuted),
                SizedBox(width: tok.space('tight')),
                Expanded(
                  child: Text('Needs · $summary', style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted)),
                ),
                Icon(_needsOpen ? Icons.expand_less : Icons.expand_more, size: 16, color: tok.textMuted),
              ],
            ),
          ),
          if (_needsOpen)
            for (final p in rows)
              Padding(
                padding: EdgeInsets.only(left: 22, top: tok.space('xtight')),
                child: Text(
                  '${p['name'] ?? 'Guest'}: '
                  '${[...((p['dietary'] as List?) ?? const []), ...((p['access'] as List?) ?? const [])].map((k) => _needLabel('$k')).join(', ')}'
                  '${'${p['note'] ?? ''}'.isNotEmpty ? ' · ${p['note']}' : ''}',
                  style: tok.bodyStyle('xs'),
                ),
              ),
          if (_needsOpen)
            Padding(
              padding: EdgeInsets.only(left: 22, top: tok.space('xtight')),
              child: Text('Only hosts see this – never repeat a name with a need to the group.',
                  style: tok.bodyStyle('xs', color: tok.textMuted)),
            ),
        ],
      ),
    );
  }

  /// THE PARTY WAITS TOGETHER (MANUAL-LIFECYCLE-AUDIT F95, Journey 70): a
  /// pair refused the last places joined the line, and the host's Let them
  /// in seated one person with no team and no partner. What the Going step
  /// holds – the heads, the team's name, the names given – goes with the
  /// place in line. Null for somebody coming alone.
  Map<String, dynamic>? _waitParty() {
    final heads = _isTeam ? widget.teamSize - 1 : _partySize;
    final team = _isTeam ? _teamName.text.trim() : '';
    final names = _guestNamesDraft();
    // F14 (Journey 72): the answers the refused Going carried – a main for
    // each person, their needs – wait with them, so being let in is not a
    // second round of the same questions.
    final answers = _asksQuestions ? _answersDraft() : const <String, dynamic>{};
    final needs = _needsDraft();
    final hasNeeds = (needs['dietary'] as List).isNotEmpty ||
        (needs['access'] as List).isNotEmpty ||
        '${needs['note']}'.isNotEmpty;
    if (heads <= 0 && team.isEmpty && answers.isEmpty && !hasNeeds) return null;
    return {
      'plus_ones': heads < 0 ? 0 : heads,
      if (team.isNotEmpty) 'team': team,
      if (names.isNotEmpty) 'guests': names,
      if (answers.isNotEmpty) 'answers': answers,
      if (hasNeeds) 'needs': needs,
    };
  }

  // The note over the button, not beside it (walk, Journey 15): side by side
  // on a device the question was cut to "Anything th…".
  Widget _waitlistJoin(DesignTokens tok) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _waitNote,
          decoration: const InputDecoration(
            isDense: true,
            hintText: 'Anything the host should know? (optional)',
            border: OutlineInputBorder(),
          ),
          style: tok.bodyStyle('sm'),
        ),
        SizedBox(height: tok.space('tight')),
        FilledButton.tonal(
          onPressed: () {
            widget.onJoinWaitlist?.call(_waitNote.text.trim(), party: _waitParty());
            _waitNote.clear();
          },
          child: const Text('Join the waitlist'),
        ),
      ],
    );
  }

  // The page's "be the first" line is for a card nobody has touched. A Going
  // waiting on its chip-in, or on the host, is an answer (walk, Journey 35: a
  // runner said Going on a pay-to-hold race and read "Nobody's answered yet –
  // be the first." under her own answer).
  bool get _untouched {
    final pending = (widget.counts['pending'] as num?)?.toInt() ?? 0;
    return pending == 0 && (_myStatus.isEmpty || _myStatus == 'no');
  }

  Widget _peopleList(DesignTokens tok, int going, int maybe, int notResponded) {
    if (going == 0 && maybe == 0) {
      // The card's tally above already says who is holding a spot.
      if (!_untouched) return const SizedBox.shrink();
      return widget.emptyWidget ??
          Text("Nobody's in yet – be the first.", style: tok.bodyStyle('xs', color: tok.textMuted));
    }
    final rows = <Widget>[];
    for (final p in widget.going) {
      rows.add(_personRow(tok, p, 'going'));
    }
    for (final p in widget.maybe) {
      rows.add(_personRow(tok, p, 'maybe'));
    }
    // Hosts see who hasn't answered, and can answer for them.
    if (widget.isHost && widget.notResponded.isNotEmpty) {
      rows.add(Padding(
        padding: EdgeInsets.only(top: tok.space('tight'), bottom: tok.space('xtight')),
        child: Text(
          "$notResponded haven't answered",
          style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted),
        ),
      ));
      for (final p in widget.notResponded) {
        rows.add(_personRow(tok, p, null));
      }
    }
    final visible = _showAll ? rows : rows.take(8).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ...visible,
        if (rows.length > 8)
          TextButton(
            onPressed: () => setState(() => _showAll = !_showAll),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: Text(_showAll ? 'Show fewer' : 'Show all (${rows.length})'),
          ),
      ],
    );
  }

  Widget _personRow(DesignTokens tok, Map<String, dynamic> p, String? status) {
    final name = '${p['name'] ?? 'Guest'}';
    final plus = _int(p['plus_ones']);
    final note = '${p['note'] ?? ''}';
    final key = '${p['key'] ?? ''}';
    // GUESTS §1: the people they are bringing, named where the page asked
    // and they said. A partly-named party shows both — "Priya + Ana +1" is
    // the honest reading, and the gap is the fact the host acts on.
    final brought = (p['guests'] is List)
        ? (p['guests'] as List).map((e) => '$e').where((n) => n.isNotEmpty).toList()
        : const <String>[];
    final unnamed = plus - brought.length;
    final party = brought.isEmpty
        ? (plus > 0 ? ' +$plus' : '')
        : ' + ${brought.join(', ')}${unnamed > 0 ? ' +$unnamed' : ''}';
    // TEAMS: a team that gave itself a name leads with it – "Cup Runneth
    // Over · Mia + Kit". One that didn't already reads as its people.
    final team = '${p['team'] ?? ''}'.trim();
    final teamLabel = team.isNotEmpty && team != [name, ...brought].join(' & ') ? '$team · ' : '';
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('xtight')),
      child: Row(
        children: [
          Icon(
            status == null ? Icons.radio_button_unchecked : _icons[status],
            size: 14,
            color: status == 'going'
                ? tok.toneText('success')
                : (status == 'maybe' ? tok.toneText('warning') : tok.textMuted),
          ),
          SizedBox(width: tok.space('tight')),
          Expanded(
            // A name was inert everywhere in the product. It is a tap now when
            // the platform can say anything about the person — which needs a
            // member key, so a plus-one somebody brought (a name, not an
            // identity) stays plain text, correctly.
            child: (key.isEmpty || widget.onOpenPerson == null)
                ? Text(
                    '$teamLabel$name$party${note.isNotEmpty && widget.isHost ? ' · $note' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tok.bodyStyle('sm'),
                  )
                : InkWell(
                    onTap: () => widget.onOpenPerson!(key),
                    borderRadius: tok.brFor('control'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '$teamLabel$name$party${note.isNotEmpty && widget.isHost ? ' · $note' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tok.bodyStyle('sm'),
                      ),
                    ),
                  ),
          ),
          // CHECK-IN: arrived. Only on rows the server marked – hosts always,
          // guests when the host shows who is here.
          if (p['here'] == true)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle, size: 14, color: tok.toneText('success')),
                  const SizedBox(width: 3),
                  Text(_hereLabel(p), style: tok.bodyStyle('xs', color: tok.toneText('success'))),
                ],
              ),
            ),
          if (status == null && widget.isHost && key.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: 'Answer for $name',
              onSelected: (s) => widget.onAnswerFor(key, s),
              itemBuilder: (_) => [
                for (final o in widget.options)
                  PopupMenuItem(value: o, child: Text(_labels[o] ?? o)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text('Answer for them', style: tok.bodyStyle('xs', color: tok.accentInk)),
              ),
            ),
        ],
      ),
    );
  }

  static int _int(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;

  static String _prettyDate(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${months[d.month - 1]} ${d.day}';
  }
}

/// CALLS-PLAN §2: "here" for somebody at the door, "joined" for somebody who
/// joined the call – with the time when the server sent one (hosts only).
String _hereLabel(Map p) {
  if (p['here_how'] != 'joined') return 'here';
  final at = DateTime.tryParse('${p['here_at'] ?? ''}');
  return at == null ? 'joined' : 'joined ${DateFormat.jm().format(at.toLocal())}';
}


/// SETTINGS-PLAN §4 — CHIP-IN, as the RSVP card needs it: the owner's handles
/// (provider → handle), the amount when the host set one, whether a spot
/// waits for it, and the event's name for the payment's note.
class _ChipIn {
  const _ChipIn({
    required this.handles,
    required this.amount,
    required this.amountText,
    required this.required,
    required this.note,
  });

  final Map<String, String> handles;
  final num? amount;
  final String amountText;
  final bool required;
  final String note;

  /// The providers a chip-in can go to, in the order the buttons show them,
  /// named as their own apps name themselves.
  static const providers = {'venmo': 'Venmo', 'cashapp': 'Cash App', 'paypal': 'PayPal'};

  /// The provider's own pay link, web-openable (it hands over to the app
  /// where there is one): Venmo takes the amount and a note, Cash App and
  /// PayPal.me the amount as the last part of the path.
  static String url(String provider, String handle, num? amount, String note) {
    final h = Uri.encodeComponent(handle.replaceFirst(RegExp(r'^[@$]'), ''));
    final amt = amount == null ? null : (amount == amount.roundToDouble() ? amount.toInt().toString() : amount.toStringAsFixed(2));
    switch (provider) {
      case 'venmo':
        return Uri.https('venmo.com', '/', {
          'txn': 'pay',
          'recipients': handle.replaceFirst('@', ''),
          if (amt != null) 'amount': amt,
          if (note.isNotEmpty) 'note': 'Chip-in: $note',
        }).toString();
      case 'cashapp':
        return 'https://cash.app/\$$h${amt == null ? '' : '/$amt'}';
      default:
        return 'https://paypal.me/$h${amt == null ? '' : '/$amt'}';
    }
  }
}
