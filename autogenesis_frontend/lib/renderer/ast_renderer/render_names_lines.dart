part of '../ast_renderer.dart';

// WHO WILL SEE A NAME – the guest-facing half of the host's "Who sees names"
// choice on a people list: a sign-up sheet, who's bringing what, a date
// poll's voters, an availability grid's marks (server: Autogenesis.GuestNames).
//
// The server sends it once, at join, as $context.names_seen_by:
//   {"guest_list": audience,
//    "lists":   {<state key>: audience},
//    "actions": {<action id>: audience}}
// where each audience is everyone | answered | approved | hosts, already
// resolved against the event's guest-list setting. The server enforces the
// level at egress – a name this viewer may not see never arrives – so this
// only says it out loud, in the same words everywhere, and only where it
// tells the guest something: a list that shows names to everyone on an event
// whose guest list is open to everyone says nothing.

/// The state key an expression reads first (`$state.dishes | …` → dishes).
String _namesBoundKey(dynamic expr) {
  if (expr is! String) return '';
  var s = expr.trim();
  if (s.startsWith(r'$state.')) s = s.substring(7);
  final m = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*').firstMatch(s);
  return m == null ? '' : m.group(0)!;
}

Map<String, dynamic>? _namesSeenBy(Map<String, dynamic> state) {
  final ctx = state[r'$context'];
  if (ctx is! Map) return null;
  final seen = ctx['names_seen_by'];
  return seen is Map ? Map<String, dynamic>.from(seen) : null;
}

/// Who sees the names on the people list [node] shows, or null when the
/// server did not name what it shows a people list.
String? _namesListAudience(Map<String, dynamic> node, Map<String, dynamic> state) {
  final lists = _namesSeenBy(state)?['lists'];
  if (lists is! Map) return null;
  final type = '${node['type'] ?? ''}';
  final keys = <String>[
    _namesBoundKey(node['data_source']),
    if (node['collection'] is String) '${node['collection']}',
    _namesBoundKey(node['source']),
    if (type == 'DatePoll' && node['collection'] == null) 'date_votes',
    if (type == 'PlaceVote' && node['collection'] == null) 'place_votes',
  ];
  for (final k in keys) {
    final a = k.isEmpty ? null : lists[k];
    if (a is String && a.isNotEmpty) return a;
  }
  return null;
}

bool _namesWorthSaying(String audience, Map<String, dynamic>? seen) =>
    audience != 'everyone' || '${seen?['guest_list'] ?? 'everyone'}' != 'everyone';

String _namesListLine(String audience) => switch (audience) {
      'hosts' => 'Only the hosts see the names here.',
      'answered' => "The hosts and guests who've answered see the names here.",
      'approved' => "The hosts and guests they've let in see the names here.",
      _ => 'Everyone at the event sees the names here.',
    };

String _namesActionLine(String audience) => switch (audience) {
      'hosts' => 'Only the hosts will see your name.',
      'answered' => "The hosts and guests who've answered will see your name.",
      'approved' => "The hosts and guests they've let in will see your name.",
      _ => 'Everyone at the event will see your name.',
    };

/// Does [node] show a people list the host can set "Who sees names" on? A
/// DatePoll and an AvailabilityGrid always do; a List, Table or Leaderboard
/// when the server named what it reads one.
bool _namesBlock(Map<String, dynamic> node, Map<String, dynamic> state) {
  final type = '${node['type'] ?? ''}';
  // A PlaceVote too (Sep 25 2026): who put a place up and who voted.
  if (type == 'DatePoll' || type == 'PlaceVote' || type == 'AvailabilityGrid') return true;
  if (type != 'List' && type != 'Table' && type != 'Leaderboard') return false;
  return node['identity'] != null || _namesListAudience(node, state) != null;
}

extension _NamesLineBuilders on _RenderNode {
  /// A people list, with who sees its names underneath. Not inside a row: a
  /// nested list repeats per row, and one line per row would be noise.
  Widget _withNamesLine(BuildContext context, Widget child) {
    if (state[r'$item'] != null) return child;
    final audience = _namesListAudience(node, state);
    if (audience == null || !_namesWorthSaying(audience, _namesSeenBy(state))) {
      return child;
    }
    return _namesCaptioned(context, child, _namesListLine(audience), TextAlign.start);
  }

  /// A button that puts the tapper's name on a people list, with who will see
  /// it underneath. Row buttons (a claim on each item) are left alone – the
  /// list they sit in already says it once.
  Widget _withNamesActionLine(BuildContext context, Widget child) {
    if (state[r'$item'] != null) return child;
    final id = node['action_id'];
    final seen = _namesSeenBy(state);
    final actions = seen?['actions'];
    if (id is! String || actions is! Map) return child;
    final audience = actions[id];
    if (audience is! String || !_namesWorthSaying(audience, seen)) return child;
    final align = switch ('${node['align'] ?? ''}') {
      'center' => TextAlign.center,
      'end' => TextAlign.end,
      _ => TextAlign.start,
    };
    return _namesCaptioned(context, child, _namesActionLine(audience), align, mayBeLoose: true);
  }

  Widget _namesCaptioned(
    BuildContext context,
    Widget child,
    String line,
    TextAlign align, {
    bool mayBeLoose = false,
  }) {
    // A block that drew nothing (not this viewer's to see) gets no line.
    if (child is SizedBox && child.width == 0 && child.height == 0) return child;
    final tok = t(context);
    Widget column(CrossAxisAlignment cross) => Column(
          crossAxisAlignment: cross,
          mainAxisSize: MainAxisSize.min,
          children: [
            child,
            SizedBox(height: tok.space('xtight')),
            Text(line, textAlign: align, style: tok.bodyStyle('xs', color: tok.textFaint)),
          ],
        );
    // A list is a block and always stretches, the way _withHostList does – no
    // LayoutBuilder, which cannot answer an intrinsic query. A button may sit
    // in a loose row, where stretching would take the whole line; it already
    // lays out through a LayoutBuilder of its own, so asking here costs
    // nothing it does not already pay.
    if (!mayBeLoose) return column(CrossAxisAlignment.stretch);
    return LayoutBuilder(
      builder: (context, c) =>
          column(c.hasTightWidth ? CrossAxisAlignment.stretch : CrossAxisAlignment.start),
    );
  }
}
