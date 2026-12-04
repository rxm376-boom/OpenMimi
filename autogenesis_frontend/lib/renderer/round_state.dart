// COMPONENT-CONTRACT-PLAN §4 – A PAST ROUND'S MEMORIES PAGE.
//
// A series is one tile in the memories gallery; a round opened from it draws
// the event's Memories page filled from what that round's reset kept. This is
// that filling, pure, so it can be tested without an event screen:
//
//   * the page is Memories (and the moment "after");
//   * the round's per-round state and per-round rows lie over the live ones
//     (the server sends them only to a viewer the Past rounds gate admits –
//     anyone else sees the live event's, which they already can);
//   * the photo drop shows the pictures taken in that round only, and takes
//     no new ones – a picture added now belongs to the live round.

import 'renderer_clock.dart';

Map<String, dynamic> stateForRound(Map<String, dynamic> state, Map<String, dynamic> view) {
  final out = stateOnPage(state, 'after');
  final kept = <String, dynamic>{
    if (view['state'] is Map) ...Map<String, dynamic>.from(view['state'] as Map),
    if (view['collections'] is Map) ...Map<String, dynamic>.from(view['collections'] as Map),
  };
  if (kept.isNotEmpty) {
    out[r'$state'] = {...(out[r'$state'] as Map? ?? const {}), ...kept};
  }

  final ctx = Map<String, dynamic>.from(out[r'$context'] as Map);
  final ev = Map<String, dynamic>.from(ctx['event'] as Map);
  ev['phase'] = 'after';
  if (view['round'] is int) ev['round'] = view['round'];
  ctx['event'] = ev;
  out[r'$context'] = ctx;

  final from = DateTime.tryParse('${view['from'] ?? ''}');
  final to = DateTime.tryParse('${view['to'] ?? ''}');
  final mem = out[r'$memories'];
  if (mem is Map) {
    bool inRound(Object? item) {
      if (from == null && to == null) return false;
      final at = item is Map ? DateTime.tryParse('${item['at'] ?? ''}') : null;
      if (at == null) return false;
      return (from == null || !at.isBefore(from)) && (to == null || at.isBefore(to));
    }

    out[r'$memories'] = {
      ...Map<String, dynamic>.from(mem),
      'can_add': false,
      'items': [
        for (final i in (mem['items'] as List? ?? const [])) if (inRound(i)) i,
      ],
    };
  }
  return out;
}
