// ROUNDS-PLAN — "Past rounds": what "resets itself the morning after" keeps.
// Every rollover archives the round (who came, the per-round state, the
// per-round collections); this sheet is the platform's read of that
// archive, opened from the NextUp block's round line. Hosts and admitted
// members see who came and the round's state; anyone else sees the dates
// and the counts (the server decides).

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import 'mimi_panel_theme.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// "Start the next meeting?" – the one confirm every "Start next …" door asks,
/// in the event's own word for a round (WALK, Sep 23 2026: the button said
/// "Start next meeting" and three copies of this dialog all said "round").
Future<bool> confirmNextRound(BuildContext context, BuildChannelService svc) async {
  final label = svc.build?['round_label']?.toString().trim() ?? '';
  final noun = (label.isEmpty ? 'round' : label).toLowerCase();
  final ok = await showDialog<bool>(
    context: context,
    builder: (dCtx) => AlertDialog(
      title: Text('Start the next $noun?'),
      content: Text(
        "This $noun's answers and entries move to Past ${noun}s, and the event starts "
        'fresh for the next one. The guest list and everything else stay as they are.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dCtx, true), child: Text('Start next $noun')),
      ],
    ),
  );
  return ok == true;
}

/// What the confirm's "Start next …" did, in the same word.
String nextRoundDoneLine(BuildChannelService svc) {
  final label = svc.build?['round_label']?.toString().trim() ?? '';
  final noun = (label.isEmpty ? 'round' : label).toLowerCase();
  return 'A fresh $noun – the last one is in Past ${noun}s.';
}

Future<void> showPastRoundsSheet(BuildContext context, BuildChannelService svc) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => MimiPanelTheme(child: _PastRoundsSheet(svc: svc)),
  );
}

class _PastRoundsSheet extends StatefulWidget {
  const _PastRoundsSheet({required this.svc});
  final BuildChannelService svc;

  @override
  State<_PastRoundsSheet> createState() => _PastRoundsSheetState();
}

class _PastRoundsSheetState extends State<_PastRoundsSheet> {
  List<Map<String, dynamic>>? _rounds;
  // UX-AUDIT-7 H3: one line per regular, across the rounds above. Host-only —
  // the server sends an empty list to everybody else.
  List<Map<String, dynamic>> _regulars = const [];
  final Set<int> _open = {};
  String get _noun => widget.svc.build?['round_label']?.toString() ?? 'Round';
  String get _word => (_noun.trim().isEmpty ? 'round' : _noun.trim()).toLowerCase();

  @override
  void initState() {
    super.initState();
    widget.svc.epochHistory().then((r) {
      if (mounted) {
        setState(() {
          _rounds = r;
          _regulars = widget.svc.lastRegulars;
        });
      }
    });
  }

  // UX-AUDIT-7 H3 — THE PATTERN, WHERE THEY WOULD LOOK.
  //
  // This sheet already held who came per round; what it could not do was let a
  // host see ACROSS them. So a regular who stopped coming in February was
  // written in as Going every Thursday since, and noticing meant comparing
  // four sheets by eye with every Going looking the same.
  //
  // "Priya · ●○○○" answers in a glance what four sheets answer in five
  // minutes: a filled dot is an answer they gave or an arrival the door saw,
  // a hollow one is the platform writing their Going for them, a dash is
  // neither.
  Widget _regularsSection() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Regulars',
              style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700, color: context.house.text)),
          const SizedBox(height: 2),
          Text(
            'Everyone on "every time", oldest ${_word} first. A hollow dot is a Going we wrote for them.',
            style: TextStyle(fontSize: MimiType.micro, color: Colors.black54),
          ),
          const SizedBox(height: 6),
          for (final p in _regulars)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  // SEND-PLAN §1 (owner, Sep 19 2026): the name and the
                  // per-round marks only. A "paused" flag rode here and is
                  // gone – it is derived from whether that guest has opened
                  // the event, which is something they did with a MESSAGE and
                  // no host surface may read. The marks below are answers they
                  // gave and arrivals the door saw, which the host has.
                  Expanded(
                    child: Text(
                      '${p['name'] ?? 'Guest'}',
                      style: TextStyle(fontSize: MimiType.body, color: context.house.text),
                    ),
                  ),
                  Text(
                    _marks(p['marks']),
                    style: TextStyle(fontSize: MimiType.body, letterSpacing: 2, color: context.house.text),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _marks(dynamic raw) {
    if (raw is! List) return '';
    return raw.map((m) {
      switch ('$m') {
        case 'came':
          return '●';
        case 'carried':
          return '○';
        case 'missed':
          return '·';
        default:
          return ' ';
      }
    }).join();
  }

  Widget _offRow(Map<String, dynamic> r) {
    final title = widget.svc.build?['title']?.toString() ?? '';
    final note = '${r['note'] ?? ''}'.trim();
    final why = r['off'] == 'lapsed'
        ? 'No day was set that ${_noun.toLowerCase()}'
        : (note.isNotEmpty ? 'Called off – $note' : 'Called off');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: context.house.hairline),
            ),
            child: const Icon(Icons.remove, size: 14, color: Colors.black45),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${title.isEmpty ? 'Nothing' : 'No $title'} – ${_pretty('${r['date'] ?? ''}')}',
                  style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: Colors.black54),
                ),
                Text(why, style: const TextStyle(fontSize: MimiType.caption, color: Colors.black54)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _pretty(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  // A record's ids, keys and timestamps are storage, not words.
  static bool _looksLikeId(String s) =>
      RegExp(r'^(\d+|[a-z]{1,3}\d+|[a-z]+[_:-][\w:-]+|[0-9a-f-]{16,}|\d{4}-\d{2}-\d{2}.*)$').hasMatch(s.trim());

  /// One readable line per archived state key: a string shows itself, a
  /// number its value, a map its non-empty string fields, a list its records
  /// by their words (its count when they have none).
  List<String> _stateLines(Map<String, dynamic> state) {
    final out = <String>[];
    state.forEach((k, v) {
      final label = k.replaceAll(RegExp(r'[_-]+'), ' ');
      if (v is String) {
        if (v.trim().isNotEmpty) out.add('$label: ${v.trim()}');
      } else if (v is num || v is bool) {
        out.add('$label: $v');
      } else if (v is List) {
        // WHO DID WHAT, NOT STORAGE (walk, Journey 16): "signed up: 3
        // entries" told the host nothing. A list of records names each one by
        // its words ("Kwame – Tideline sweep"); a list of words lists them.
        final named = [
          for (final e in v)
            if (e is String && e.trim().isNotEmpty)
              e.trim()
            // Who took which item, worded by the server ("Tess Vale – Red
            // torches"): a claims fill's own two words were the item twice.
            else if (e is Map && e['_line'] is String && (e['_line'] as String).trim().isNotEmpty)
              (e['_line'] as String).trim()
            else if (e is Map)
              [
                for (final f in e.values)
                  if (f is String && f.trim().isNotEmpty && !_looksLikeId(f)) f.trim(),
              ].take(2).join(' – '),
        ].where((s) => s.isNotEmpty).toList();
        if (named.isNotEmpty) {
          final shown = named.take(6).join(', ');
          out.add('$label: $shown${named.length > 6 ? ' and ${named.length - 6} more' : ''}');
        } else if (v.isNotEmpty) {
          out.add('$label: ${v.length} ${v.length == 1 ? 'entry' : 'entries'}');
        }
      } else if (v is Map) {
        final parts = <String>[];
        v.forEach((fk, fv) {
          if (fv is String && fv.trim().isNotEmpty) parts.add(fv.trim());
          if (fv is num && fv != 0) parts.add('$fk $fv');
        });
        if (parts.isNotEmpty) out.add('$label: ${parts.join(' · ')}');
      }
    });
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final rounds = _rounds;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Past ${_noun.toLowerCase()}s', style: roleStyle(TextRole.section, color: context.house.text, house: context.house)),
              const SizedBox(height: 4),
              // WALK (Sep 23 2026): the event's own word, in plain terms – a
              // Book Club's sheet said "Each round is archived when the event
              // resets".
              Text(
                "Each $_word's answers and entries, kept after it ends – who came, and what it held.",
                style: const TextStyle(fontSize: MimiType.caption, color: Colors.black54),
              ),
              const SizedBox(height: 12),
              if (rounds == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                )
              else if (rounds.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text('Nothing here yet – the first $_word lands here once it ends.',
                      style: const TextStyle(fontSize: MimiType.body, color: Colors.black54)),
                )
              else ...[
                if (_regulars.isNotEmpty) _regularsSection(),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: rounds.length,
                    separatorBuilder: (_, __) => Divider(height: 1, color: context.house.hairline),
                    itemBuilder: (context, i) {
                      final r = rounds[i];
                      // ROUND-DAY-PLAN: a round that did not happen – called
                      // off, or a round whose day was never set. It keeps its
                      // place in the record and says why, and nothing else:
                      // no number, no headcount, nobody's answer.
                      if (r['off'] is String) return _offRow(r);
                      final n = r['round'] is int ? r['round'] as int : i + 1;
                      final headcount = r['headcount'] is int ? r['headcount'] as int : 0;
                      final responded = r['responded'] is int ? r['responded'] as int : 0;
                      final came = r['came'] is List
                          ? (r['came'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                          : const <Map<String, dynamic>>[];
                      final state = r['state'] is Map ? Map<String, dynamic>.from(r['state'] as Map) : const <String, dynamic>{};
                      final colls = r['collections'] is Map ? Map<String, dynamic>.from(r['collections'] as Map) : const <String, dynamic>{};
                      // What each list held, by its own words when the server
                      // sent them (hosts): "entrants: Mia Kowalski, Rae and Kit"
                      // rather than "entrants: 4 entries" (walk, Journey 33).
                      final records = r['records'] is Map ? Map<String, dynamic>.from(r['records'] as Map) : const <String, dynamic>{};
                      // F79 (Journey 63): the sessions the round held – each
                      // run, its day and who was in – where a week of runs
                      // read "Nobody answered".
                      final sessions = r['sessions'] is List ? (r['sessions'] as List).whereType<Map>().toList() : const <Map>[];
                      final lines = [
                        for (final s in sessions)
                          () {
                            final names = s['names'] is List ? (s['names'] as List).map((e) => '$e').toList() : const <String>[];
                            final going = s['going'] is num ? (s['going'] as num).toInt() : names.length;
                            return '${s['title'] ?? ''} · ${_pretty('${s['date'] ?? ''}')}: '
                                '${going == 0 ? 'nobody in' : '$going in'}${names.isEmpty ? '' : ' – ${names.join(', ')}'}';
                          }(),
                        ..._stateLines(state),
                        for (final e in colls.entries)
                          if (e.value is int && (e.value as int) > 0)
                            ...(records[e.key] is List
                                ? _stateLines({e.key: records[e.key]})
                                : ['${e.key.replaceAll(RegExp(r'[_-]+'), ' ')}: ${e.value} ${e.value == 1 ? 'entry' : 'entries'}']),
                      ];
                      final open = _open.contains(i);
                      final hasMore = came.isNotEmpty || lines.isNotEmpty;
                      return InkWell(
                        onTap: hasMore ? () => setState(() => open ? _open.remove(i) : _open.add(i)) : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 30,
                                    height: 30,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(color: context.house.soft, shape: BoxShape.circle),
                                    child: Text('$n', style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: context.house.text)),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text('$_noun $n · ${_pretty('${r['date'] ?? ''}')}',
                                            style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: context.house.text)),
                                        Text(
                                          headcount > 0
                                              ? '$headcount came${responded > headcount ? ' · $responded answered' : ''}'
                                              : (responded > 0 ? '$responded answered' : 'Nobody answered that $_word'),
                                          style: const TextStyle(fontSize: MimiType.caption, color: Colors.black54),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (hasMore) Icon(open ? Icons.expand_less : Icons.expand_more, size: 18, color: Colors.black45),
                                ],
                              ),
                              if (open) ...[
                                const SizedBox(height: 8),
                                if (came.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 40, bottom: 4),
                                    child: Text(
                                      came
                                          // UX-AUDIT-7 H3: and which of these
                                          // Goings the platform wrote on a
                                          // standing "every time" rather than
                                          // somebody giving it. It has been on
                                          // the row since "every week" shipped
                                          // and reached no host surface, which
                                          // is what made a carried answer
                                          // indistinguishable from a real one.
                                          .map((p) =>
                                              '${p['name'] ?? 'Guest'}${(p['plus_ones'] is int && (p['plus_ones'] as int) > 0) ? ' +${p['plus_ones']}' : ''}${p['status'] == 'maybe' ? ' (maybe)' : ''}${p['carried'] == true ? ' (carried)' : ''}')
                                          .join(', '),
                                      style: TextStyle(fontSize: MimiType.rowLine, color: context.house.text),
                                    ),
                                  ),
                                for (final l in lines)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 40, bottom: 2),
                                    child: Text(l, style: const TextStyle(fontSize: MimiType.caption, color: Colors.black87)),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
