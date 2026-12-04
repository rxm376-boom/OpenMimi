// DESK-PLAN §1/§2/§5 — WHAT A DESK ROW SHOWS.
//
// The desk was a list of sentences with a Send button: every row's action was
// say-something, flip-a-switch, or open-a-surface-that-already-exists. What was
// missing is the middle — showing the host the facts behind the concern so they
// can decide, instead of asking them to trust a one-line summary and then go
// and find the thing themselves.
//
// A row earns a widget when the decision needs data the sentence cannot hold,
// and the widget is a VIEW over facts the platform already has plus verbs that
// already exist. THIS FILE HOLDS NO VOCABULARY OF ITS OWN: every button here
// carries an action map the server built (the same shape a row's own action
// has), and this sheet hands it straight back to the desk, which runs it
// through the one switch it has always had. A widget shows and proposes; the
// verb acts.
//
// THE PAYLOAD IS SHARED. The views live once in `desk["views"]` and a row
// carries the key, because rain, heat and daylight are three rows of one family
// that all open the forecast. What the row was ABOUT travels separately, as
// `view_focus`, because the emphasis belongs to the row and the data to the
// event: the heat row came to read the temperature, the rain row the
// precipitation, the daylight row the hour the light goes.
//
// Five kinds, one per row family that earns one (EventBrief.view_key/1):
//   forecast  the week, each day with its own hours; any day a move
//   coverage  the bring list with the open rows marked
//   rides     who is driving, who needs a lift, how many seats
//   roster    who has not answered at all
//   asks      who said what, per question

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'mimi_panel_theme.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Open a row's widget. Resolves to the action map the host chose (a day in
/// the forecast strip, one of the buttons underneath), or null if they closed
/// it — the DESK runs it, so nothing here needs the channel.
///
/// `rowLabel`/`rowAction` are the row's own button, passed through rather than
/// re-sent by the server: the widget's last button IS the row's, so the two
/// cannot come to word the same act differently.
Future<Map<String, dynamic>?> showDeskViewSheet(
  BuildContext context,
  Map<String, dynamic> view, {
  String? focus,
  String? rowDetail,
  String? rowLabel,
  Map<String, dynamic>? rowAction,
  DesignTokens? tokens,
}) {
  final ambient = Theme.of(context);

  final sheet = _DeskViewSheet(
    view: view,
    focus: focus,
    rowDetail: rowDetail,
    rowLabel: rowLabel,
    rowAction: rowAction,
    tokens: tokens,
  );

  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => tokens == null ? MimiPanelTheme(child: sheet) : Theme(data: ambient, child: sheet),
  );
}

class _DeskViewSheet extends StatefulWidget {
  const _DeskViewSheet({
    required this.view,
    this.focus,
    this.rowDetail,
    this.rowLabel,
    this.rowAction,
    this.tokens,
  });

  final Map<String, dynamic> view;
  final String? focus;
  final String? rowDetail;
  final String? rowLabel;
  final Map<String, dynamic>? rowAction;
  final DesignTokens? tokens;

  @override
  State<_DeskViewSheet> createState() => _DeskViewSheetState();
}

class _DeskViewSheetState extends State<_DeskViewSheet> {
  /// The day the band is drawing. Defaults to the event's own.
  String _day = '';

  /// Which questions are unfolded (asks). The one the row named starts open.
  final Set<String> _openAsks = {};

  @override
  void initState() {
    super.initState();
    _day = '${widget.view['date'] ?? ''}';
    if (_day.isEmpty) {
      final days = _mapList('days');
      if (days.isNotEmpty) _day = '${days.first['date'] ?? ''}';
    }
    final focus = widget.focus;
    if (_kind == 'asks' && focus != null && focus.isNotEmpty) _openAsks.add(focus);
  }

  // The same eight roles the desk resolves, falling back to Mimi's own panel
  // palette when the widget opens somewhere with no event theme.
  DesignTokens? get _t => widget.tokens;
  Color get _ink => _t?.accent ?? context.house.text;
  Color get _onInk => _t?.onAccent ?? Colors.white;
  Color get _bg => _t?.bg ?? context.house.ground;
  Color get _card => _t?.surface ?? Colors.white;
  Color get _border => _t?.border ?? context.house.hairline;
  Color get _field => _t?.border ?? context.house.field;
  Color get _body => _t?.textStrong ?? context.house.text;
  Color get _muted => _t?.textMuted ?? context.house.muted;

  String get _kind => '${widget.view['kind'] ?? ''}';
  String get _focus => widget.focus ?? '';

  List<Map<String, dynamic>> _mapList(String key) {
    final raw = widget.view[key];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Map<String, dynamic> _selectedDay() {
    final days = _mapList('days');
    if (days.isEmpty) return const {};
    return days.firstWhere((d) => '${d['date'] ?? ''}' == _day, orElse: () => days.first);
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.74,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scroll) => Container(
        decoration: BoxDecoration(
          color: _bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(color: _border, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            Expanded(
              child: ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                children: [
                  _header(context),
                  const SizedBox(height: 14),
                  ..._bodyFor(context),
                  const SizedBox(height: 18),
                  ..._actions(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    // The row's own sentence is the subtitle wherever it has one: it is what
    // says WHY this is open ("Nobody has claimed a vegetarian dish yet"), and
    // it is the one line the list itself cannot show.
    final subtitle = (widget.rowDetail?.trim().isNotEmpty == true)
        ? widget.rowDetail!.trim()
        : '${widget.view['subtitle'] ?? ''}';
    final summary = '${widget.view['summary'] ?? ''}';
    final place = '${widget.view['place'] ?? ''}';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${widget.view['title'] ?? ''}',
                  style: roleStyle(TextRole.section, tokens: _t, color: _body, house: context.house)),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(subtitle, style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: _muted)),
              ],
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(summary, style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600, color: _muted)),
              ],
              if (place.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(children: [
                  Icon(Icons.place_outlined, size: 13, color: _muted),
                  const SizedBox(width: 3),
                  Flexible(child: Text(place, style: TextStyle(fontSize: MimiType.caption, color: _muted))),
                ]),
              ],
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.close, size: 20),
          color: _muted,
          onPressed: () => Navigator.of(context).pop(),
          tooltip: 'Close',
        ),
      ],
    );
  }

  List<Widget> _bodyFor(BuildContext context) {
    switch (_kind) {
      case 'forecast':
        return _forecastBody(context);
      case 'coverage':
        return _coverageBody();
      case 'rides':
        return _ridesBody();
      case 'roster':
        return _rosterBody();
      case 'asks':
        return _asksBody();
      default:
        return const [];
    }
  }

  // ── the buttons ─────────────────────────────────────────────────────────
  //
  // The view's own generic acts, then THE ROW'S OWN — passed in rather than
  // re-sent, so the sheet's last button and the row's button are one thing.
  List<Widget> _actions(BuildContext context) {
    final acts = <Map<String, dynamic>>[..._mapList('actions')];
    final rowAction = widget.rowAction;
    final rowLabel = widget.rowLabel;
    if (rowAction != null && rowAction.isNotEmpty && rowLabel != null && rowLabel.isNotEmpty) {
      acts.add({'label': rowLabel, 'action': rowAction});
    }
    if (acts.isEmpty) return const [];

    final out = <Widget>[];
    for (var i = 0; i < acts.length; i++) {
      final a = acts[i];
      final label = '${a['label'] ?? ''}';
      final note = '${a['note'] ?? ''}';
      if (label.isEmpty) continue;
      final action = a['action'] is Map ? Map<String, dynamic>.from(a['action']) : <String, dynamic>{};
      final lead = i == acts.length - 1;

      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The row's own act is the emphasis: it is the thing the host was
            // already being offered, and the widget is the argument for it.
            lead
                ? FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _ink,
                      foregroundColor: _onInk,
                      minimumSize: const Size(0, 46),
                      textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => Navigator.of(context).pop(action),
                    child: Text(label),
                  )
                : OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _body,
                      side: BorderSide(color: _field),
                      minimumSize: const Size(0, 46),
                      textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => Navigator.of(context).pop(action),
                    child: Text(label),
                  ),
            if (note.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(note, textAlign: TextAlign.center, style: TextStyle(fontSize: MimiType.caption, color: _muted)),
            ],
          ],
        ),
      ));
    }
    return out;
  }

  // ── §1 the forecast ─────────────────────────────────────────────────────

  List<Widget> _forecastBody(BuildContext context) {
    final days = _mapList('days');
    if (days.isEmpty) return const [];

    final day = _selectedDay();
    final hours = (day['hours'] is List)
        ? (day['hours'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    final window = widget.view['window'] is Map
        ? Map<String, dynamic>.from(widget.view['window'])
        : const <String, dynamic>{};
    final windowLabel = '${window['label'] ?? ''}';
    final unit = '${widget.view['unit'] ?? '°F'}';
    final air = widget.view['air'] is Map ? Map<String, dynamic>.from(widget.view['air']) : null;
    final isEventDay = day['current'] == true;
    final dayAction = day['action'] is Map ? Map<String, dynamic>.from(day['action']) : null;
    final sunset = '${day['sunset'] ?? ''}';

    // WHAT TIME IT IS WHERE THE EVENT IS. The server sends the venue's OFFSET,
    // never an instant — a cached "now" is stale the moment it is written —
    // and the arithmetic happens here, live, on every rebuild.
    //
    // The marker is only ever drawn on the venue's own TODAY, so `_nowAt` is
    // empty for every other day and the band stays a plain forecast. Hours
    // already past are dimmed there: a forecast for nine in the morning, read
    // at three in the afternoon, is not a decision anybody can make.
    final venueNow = _venueNow();
    final nowAt = (venueNow != null && _isoOf(venueNow) == '${day['date'] ?? ''}') ? _hhmmOf(venueNow) : '';

    return [
      // AIR FIRST when that is what the host came for: the air row opens this
      // same sheet, and the reading is the answer to it.
      if (air != null && _focus == 'air') ...[_airCard(air), const SizedBox(height: 16)],

      // WHICH DAY the band is drawing, said out loud — the strip below can
      // change it, so the band must never be ambiguous about what it is.
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Text(
              '${day['day_name'] ?? ''}${isEventDay ? '' : ' – a different day'}',
              style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w800, color: _body),
            ),
          ),
          Text('${day['high'] ?? ''} / ${day['low'] ?? ''}', style: TextStyle(fontSize: MimiType.rowLine, color: _muted)),
        ],
      ),
      const SizedBox(height: 2),
      Text(
        [
          '${day['condition'] ?? ''}',
          if ('${day['precip_chance'] ?? ''}'.isNotEmpty) '${day['precip_chance']} chance of rain',
          if (isEventDay && windowLabel.isNotEmpty) 'you are on at $windowLabel',
        ].where((s) => s.isNotEmpty).join(' · '),
        style: TextStyle(fontSize: MimiType.caption, color: _muted),
      ),
      const SizedBox(height: 10),
      _HourBand(
        key: ValueKey('band:${day['date']}'),
        hours: hours,
        unit: unit,
        focus: _focus,
        // THE WINDOW TRAVELS EVEN TO A DAY THE EVENT IS NOT ON, because that is
        // how the band opens at the same hours on every day: comparing Friday
        // at five with Saturday at five is the whole reason to look at another
        // day, and a band that starts at six in the morning on one of them is
        // not a comparison. Only the EVENT's day is lit, though — tinting
        // Saturday's five o'clock would be claiming something untrue.
        start: '${window['start'] ?? ''}',
        end: '${window['end'] ?? ''}',
        highlight: isEventDay,
        sunrise: '${day['sunrise'] ?? ''}',
        sunset: sunset,
        now: nowAt,
        card: _card,
        border: _border,
        body: _body,
        muted: _muted,
        ink: _ink,
      ),
      if (sunset.isNotEmpty || _awayClock(venueNow) != null) ...[
        const SizedBox(height: 6),
        Row(children: [
          if (sunset.isNotEmpty) ...[
            Icon(Icons.wb_twilight, size: 13, color: _muted),
            const SizedBox(width: 4),
            Text('Sunset ${_clock(sunset)}', style: TextStyle(fontSize: MimiType.caption, color: _muted)),
          ],
          // ONLY WHEN IT IS NOT ALSO THAT TIME HERE. On a local event this
          // line would be telling the host what their own clock already says;
          // on a trip it is the one thing the band cannot show them.
          if (_awayClock(venueNow) != null) ...[
            if (sunset.isNotEmpty) Text('  ·  ', style: TextStyle(fontSize: MimiType.caption, color: _muted)),
            Icon(Icons.schedule, size: 13, color: _muted),
            const SizedBox(width: 4),
            Text('It is ${_awayClock(venueNow)} there', style: TextStyle(fontSize: MimiType.caption, color: _muted)),
          ],
        ]),
      ],
      const SizedBox(height: 18),
      _sectionLabel('The week'),
      const SizedBox(height: 8),
      SizedBox(
        height: 112,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: days.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) => _dayCard(days[i]),
        ),
      ),
      const SizedBox(height: 8),
      // THE MOVE IS DECIDED ON THE HOURS, not on one daily number: selecting a
      // day redraws the band above, and only then is moving to it offered.
      if (dayAction != null) ...[
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: _ink,
            foregroundColor: _onInk,
            minimumSize: const Size(0, 44),
            textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700),
          ),
          icon: const Icon(Icons.event_repeat, size: 17),
          onPressed: () => Navigator.of(context).pop(dayAction),
          label: Text('Move it to ${day['day_name'] ?? 'this day'}'),
        ),
        const SizedBox(height: 4),
        Text(
          'Nothing goes out until you send the change.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: MimiType.caption, color: _muted),
        ),
      ] else
        Text(
          _moveHint(days),
          style: TextStyle(fontSize: MimiType.caption, color: _muted),
        ),
      if (air != null && _focus != 'air') ...[const SizedBox(height: 16), _airCard(air)],
      const SizedBox(height: 4),
    ];
  }

  String _moveHint(List<Map<String, dynamic>> days) {
    final movable = days.where((d) => d['action'] is Map).length;
    if (movable == 0) return 'The forecast for the days around it.';
    return 'Tap another day to see its hours – and to move it there.';
  }

  Widget _airCard(Map<String, dynamic> air) {
    final aqi = air['aqi'];
    final uv = air['uv'];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _card,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.air, size: 18, color: _muted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    if (aqi != null) 'Air ${air['category'] ?? ''} (AQI $aqi)'.trim(),
                    if (uv != null) 'UV ${air['uv_level'] ?? ''} ($uv)'.trim(),
                  ].join(' · '),
                  style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body),
                ),
                const SizedBox(height: 2),
                Text('Today, at the venue', style: TextStyle(fontSize: MimiType.caption, color: _muted)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _dayCard(Map<String, dynamic> day) {
    final date = '${day['date'] ?? ''}';
    final selected = date == _day;
    final isEventDay = day['current'] == true;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _day = date),
      child: Container(
        width: 84,
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? _ink.withValues(alpha: 0.10) : _card,
          border: Border.all(color: selected ? _ink : _border, width: selected ? 1.4 : 1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (isEventDay) ...[
                  Icon(Icons.star, size: 10, color: _muted),
                  const SizedBox(width: 3),
                ],
                Flexible(
                  child: Text('${day['day_name'] ?? ''}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: _body)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text('${day['icon'] ?? ''}', style: const TextStyle(fontSize: MimiType.heading)),
            const SizedBox(height: 4),
            Text('${day['high'] ?? ''} / ${day['low'] ?? ''}', style: TextStyle(fontSize: MimiType.caption, color: _body)),
            const SizedBox(height: 2),
            Text('${day['precip_chance'] ?? ''}', style: TextStyle(fontSize: MimiType.micro, color: _muted)),
          ],
        ),
      ),
    );
  }

  // ── §2 coverage ─────────────────────────────────────────────────────────

  List<Widget> _coverageBody() {
    final rows = _mapList('rows');
    final more = widget.view['more'] is int ? widget.view['more'] as int : 0;

    return [
      for (final r in rows) _claimRow(r),
      if (more > 0) _moreLine(more),
    ];
  }

  Widget _claimRow(Map<String, dynamic> r) {
    final claimed = r['claimed'] == true;
    final holders = (r['holders'] is List) ? (r['holders'] as List).map((e) => '$e').toList() : const <String>[];
    final needed = r['needed'] is int ? r['needed'] as int : 1;
    final have = r['have'] is int ? r['have'] as int : 0;
    final category = '${r['category'] ?? ''}';

    return _tile(
      leading: Icon(
        claimed ? Icons.check_circle : Icons.radio_button_unchecked,
        size: 18,
        color: claimed ? context.house.good : _muted,
      ),
      title: '${r['item'] ?? ''}',
      subtitle: [
        if (needed > 1) '$have of $needed',
        if (holders.isNotEmpty) holders.join(', '),
        if (holders.isEmpty && !claimed) 'Nobody yet',
        if (category.isNotEmpty) category,
      ].join(' · '),
    );
  }

  // ── §2 rides ────────────────────────────────────────────────────────────

  List<Widget> _ridesBody() {
    final rows = _mapList('rows');
    final more = widget.view['more'] is int ? widget.view['more'] as int : 0;
    final driving = rows.where((r) => r['mode'] == 'driving').toList();
    final riders = rows.where((r) => r['mode'] == 'need_ride').toList();
    final own = rows.where((r) => r['mode'] == 'own_way').toList();

    return [
      if (riders.isNotEmpty) ...[
        _sectionLabel('Needs a ride'),
        for (final r in riders) _tile(leading: Icon(Icons.hail, size: 18, color: _muted), title: '${r['name'] ?? ''}'),
        const SizedBox(height: 10),
      ],
      if (driving.isNotEmpty) ...[
        _sectionLabel('Driving'),
        for (final r in driving)
          _tile(
            leading: Icon(Icons.directions_car_outlined, size: 18, color: _muted),
            title: '${r['name'] ?? ''}',
            subtitle: _seatsLine(r['seats']),
          ),
        const SizedBox(height: 10),
      ],
      if (own.isNotEmpty) ...[
        _sectionLabel('Making their own way'),
        for (final r in own)
          _tile(leading: Icon(Icons.directions_walk, size: 18, color: _muted), title: '${r['name'] ?? ''}'),
      ],
      if (more > 0) _moreLine(more),
    ];
  }

  String _seatsLine(dynamic seats) {
    final n = seats is int ? seats : 0;
    if (n <= 0) return 'No spare seats';
    return n == 1 ? '1 spare seat' : '$n spare seats';
  }

  // ── §2 the roster ───────────────────────────────────────────────────────

  List<Widget> _rosterBody() {
    final rows = _mapList('rows');
    final more = widget.view['more'] is int ? widget.view['more'] as int : 0;

    return [
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final r in rows)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _card,
                border: Border.all(color: _border),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text('${r['name'] ?? ''}', style: TextStyle(fontSize: MimiType.rowLine, color: _body)),
            ),
        ],
      ),
      if (more > 0) _moreLine(more),
    ];
  }

  // ── §2 the asks ─────────────────────────────────────────────────────────
  //
  // FOLDED, except the one the row named. Six questions and sixty guests is a
  // scroll nobody reads, and the host arrived here about one of them.

  List<Widget> _asksBody() {
    final questions = _mapList('questions');
    final out = <Widget>[];

    for (final q in questions) {
      final key = '${q['key'] ?? ''}';
      final answered = (q['answered'] is List)
          ? (q['answered'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : const <Map<String, dynamic>>[];
      final owing = (q['owing'] is List)
          ? (q['owing'] as List).whereType<Map>().map((e) => '${e['name'] ?? ''}').toList()
          : const <String>[];
      final owingMore = q['owing_more'] is int ? q['owing_more'] as int : 0;
      final open = _openAsks.contains(key);
      final of = q['of'] is int ? q['of'] as int : answered.length + owing.length;

      out.add(Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: _card,
          border: Border.all(color: _border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => open ? _openAsks.remove(key) : _openAsks.add(key)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${q['label'] ?? ''}',
                              style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body)),
                          const SizedBox(height: 2),
                          Text(
                            '${answered.length} of $of answered${q['required'] == true ? ' · needed' : ''}',
                            style: TextStyle(fontSize: MimiType.caption, color: _muted),
                          ),
                        ],
                      ),
                    ),
                    Icon(open ? Icons.expand_less : Icons.expand_more, size: 20, color: _muted),
                  ],
                ),
              ),
            ),
            if (open)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (answered.isEmpty)
                      Text('Nobody has answered it yet', style: TextStyle(fontSize: MimiType.rowLine, color: _muted))
                    else
                      for (final a in answered)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text('${a['name'] ?? ''}',
                                    style: TextStyle(fontSize: MimiType.rowLine, color: _body)),
                              ),
                              Text('${a['value'] ?? ''}',
                                  style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: _body)),
                            ],
                          ),
                        ),
                    if (owing.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Still to answer: ${owing.join(', ')}${owingMore > 0 ? ' and $owingMore more' : ''}',
                        style: TextStyle(fontSize: MimiType.caption, color: _muted),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ));
    }
    return out;
  }

  // ── shared ──────────────────────────────────────────────────────────────

  /// The venue's own wall clock, or null when the reader never got an offset
  /// (no pin, or a forecast that failed) — in which case nothing is drawn,
  /// rather than the device's clock being passed off as the venue's.
  DateTime? _venueNow() {
    final offset = widget.view['utc_offset'];
    if (offset is! num) return null;
    return DateTime.now().toUtc().add(Duration(seconds: offset.round()));
  }

  /// The venue's clock as a phrase, but only when it differs from this
  /// device's — same hour and same day here means there is nothing to say.
  String? _awayClock(DateTime? venueNow) {
    if (venueNow == null) return null;
    final here = DateTime.now();
    if (venueNow.hour == here.hour && venueNow.day == here.day) return null;
    return _clock(_hhmmOf(venueNow));
  }

  String _isoOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _hhmmOf(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String _clock(String hhmm) {
    if (hhmm.length < 4 || !hhmm.contains(':')) return hhmm;
    final parts = hhmm.split(':');
    final h = int.tryParse(parts[0]);
    if (h == null) return hhmm;
    final suffix = h >= 12 ? 'PM' : 'AM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return parts[1] == '00' ? '$h12 $suffix' : '$h12:${parts[1]} $suffix';
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Text(
          text,
          style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: _muted),
        ),
      );

  Widget _moreLine(int more) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text('and $more more', style: TextStyle(fontSize: MimiType.caption, color: _muted)),
      );

  Widget _tile({Widget? leading, required String title, String? subtitle, String? trailing}) {
    final sub = subtitle ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _card,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 10)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: _body)),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(sub, style: TextStyle(fontSize: MimiType.caption, color: _muted)),
                ],
              ],
            ),
          ),
          if (trailing != null && trailing.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(trailing, style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: _body)),
          ],
        ],
      ),
    );
  }
}

/// THE HOUR BAND — one day, hour by hour, with the hours the event actually
/// runs in picked out, the dark hours shaded back, and the number the host came
/// to read emphasised.
///
/// A StatefulWidget for one reason: it opens SCROLLED TO THE EVENT. A band that
/// starts at six in the morning makes the host scroll to find the only part
/// they came to read, and an 8pm event is off the end of the screen.
class _HourBand extends StatefulWidget {
  const _HourBand({
    super.key,
    required this.hours,
    required this.unit,
    required this.focus,
    required this.start,
    required this.end,
    required this.highlight,
    required this.sunrise,
    required this.sunset,
    required this.now,
    required this.card,
    required this.border,
    required this.body,
    required this.muted,
    required this.ink,
  });

  final List<Map<String, dynamic>> hours;
  final String unit;
  final String focus;
  final String start;
  final String end;

  /// Is this the day the event is actually on? The window scrolls the band on
  /// every day and is drawn on that one.
  final bool highlight;
  final String sunrise;
  final String sunset;

  /// The venue's current "HH:MM", and ONLY when this band is drawing the
  /// venue's own today. Empty on every other day.
  final String now;
  final Color card;
  final Color border;
  final Color body;
  final Color muted;
  final Color ink;

  @override
  State<_HourBand> createState() => _HourBandState();
}

class _HourBandState extends State<_HourBand> {
  static const double _cellWidth = 58;
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    final first = _firstInWindow();
    _scroll = ScrollController(initialScrollOffset: first <= 1 ? 0 : (first - 1) * (_cellWidth + 6));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int _firstInWindow() {
    for (var i = 0; i < widget.hours.length; i++) {
      if (_inWindow('${widget.hours[i]['at'] ?? ''}')) return i;
    }
    return 0;
  }

  // Clock strings are "HH:MM" in the venue's own zone on every side of this, so
  // a string compare is the comparison — no parsing, and no timezone of ours.
  bool _inWindow(String clock) {
    if (clock.isEmpty || widget.start.isEmpty) return false;
    final endAt = widget.end.isEmpty ? widget.start : widget.end;
    return clock.compareTo(widget.start) >= 0 && clock.compareTo(endAt) <= 0;
  }

  bool _isDark(String clock) {
    if (clock.isEmpty) return false;
    final up = widget.sunrise;
    final down = widget.sunset;
    if (down.isEmpty) return false;
    if (clock.compareTo(down) >= 0) return true;
    return up.isNotEmpty && clock.compareTo(up) < 0;
  }

  // WHICH NUMBER THE HOST CAME TO READ. The rain row came for the chance of
  // rain, the heat row for the temperature, the daylight row for the hour the
  // light goes — one sheet, and the emphasis follows the concern.
  bool _hot(num? t) {
    if (t == null) return false;
    return widget.unit.contains('C') ? t >= 32 : t >= 90;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hours.isEmpty) {
      return Text('No hour-by-hour for this day.', style: TextStyle(fontSize: MimiType.caption, color: widget.muted));
    }

    return SizedBox(
      height: 100,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        itemCount: widget.hours.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, i) {
          final h = widget.hours[i];
          final at = '${h['at'] ?? ''}';
          final on = _inWindow(at) && widget.highlight;
          final dark = _isDark(at);
          // Same "HH:MM" shape on both sides, so a string compare is the
          // comparison — and the marked cell is the hour we are INSIDE, not
          // the next one along.
          final past = widget.now.isNotEmpty && at.compareTo(widget.now) < 0 && !_sameHour(at, widget.now);
          final isNow = widget.now.isNotEmpty && _sameHour(at, widget.now);
          final t = h['t'] is num ? h['t'] as num : null;
          final p = h['p'] is num ? h['p'] as num : null;
          final wet = p != null && p >= 50;

          final rainEmphasis = widget.focus != 'heat' && wet;
          final heatEmphasis = widget.focus == 'heat' && _hot(t);

          return Opacity(
            opacity: past ? 0.32 : (widget.highlight && !on ? 0.5 : 1),
            child: Container(
              width: _cellWidth,
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 3),
              decoration: BoxDecoration(
                color: on
                    ? widget.ink.withValues(alpha: 0.10)
                    : (dark ? widget.ink.withValues(alpha: 0.04) : widget.card),
                border: Border.all(color: on ? widget.ink : widget.border, width: on ? 1.2 : 1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(isNow ? 'now' : _short(at),
                          style: TextStyle(
                            fontSize: MimiType.micro,
                            fontWeight: FontWeight.w700,
                            color: isNow ? widget.ink : widget.body,
                          )),
                      if (dark && !isNow) ...[
                        const SizedBox(width: 2),
                        Icon(Icons.dark_mode, size: 9, color: widget.muted),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text('${h['icon'] ?? ''}', style: const TextStyle(fontSize: MimiType.lead)),
                  const SizedBox(height: 4),
                  Text(
                    t == null ? '--' : '$t°',
                    style: TextStyle(
                      fontSize: MimiType.caption,
                      fontWeight: heatEmphasis ? FontWeight.w800 : FontWeight.w400,
                      color: widget.body,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    p == null ? '' : '$p%',
                    style: TextStyle(
                      fontSize: MimiType.micro,
                      fontWeight: rainEmphasis ? FontWeight.w800 : FontWeight.w400,
                      color: rainEmphasis ? widget.body : widget.muted,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  bool _sameHour(String a, String b) =>
      a.length >= 2 && b.length >= 2 && a.substring(0, 2) == b.substring(0, 2);

  // "14:00" reads as "2" on a band where every cell is an hour on the hour.
  String _short(String clock) {
    if (!clock.contains(':')) return clock;
    final parts = clock.split(':');
    final h = int.tryParse(parts[0]);
    if (h == null) return clock;
    if (parts[1] != '00') return clock;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return h >= 12 ? '${h12}p' : '${h12}a';
  }
}
