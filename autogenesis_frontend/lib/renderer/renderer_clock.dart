// lib/renderer/renderer_clock.dart
//
// PLAY-IT-THROUGH-PLAN §2.3 — A CLOCK A PAGE CAN BE SHOWN AT.
//
// "How your event runs" draws the host's page in each phase side by side, and
// a phase is a moment in time: Beforehand is "6 days to go", On the day is
// "Happening now", Afterwards is past its own countdown. The layout already
// swaps per phase (PhaseViewScope). What did not swap is anything that read
// the device clock – so every panel said today.
//
// Two doors, because the renderer reads the time two ways:
//
//   * a WIDGET with a BuildContext asks [rendererNow] – NextUp, Countdown,
//     the online card's "Starts in";
//   * `$now` inside a binding is resolved by the static StateResolver, which
//     has no context, so it reads [kRendererNowKey] from the state map it is
//     handed. The panel's state is a private copy, never synced – this is the
//     renderer-ephemeral tier the doctrine keeps out of shared state.
//
// Absent (every real page), both answer the real clock, exactly as before.
// Games, timers and stopwatches keep the real clock on purpose: nobody plays
// a game in a preview, and a stopwatch frozen at a pretend hour reads broken.

import 'package:flutter/widgets.dart';

/// The state-map key a panel's private copy carries its moment under, as
/// milliseconds since the epoch. Never synced, never written by a page.
const String kRendererNowKey = '__renderer_now_ms__';

/// A moment the page below is drawn at. Absent = the real clock.
class RendererClock extends InheritedWidget {
  const RendererClock({super.key, required this.at, required super.child});

  final DateTime at;

  static DateTime? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RendererClock>()?.at;

  @override
  bool updateShouldNotify(RendererClock old) => old.at != at;
}

/// "Now" for a widget: the panel's moment inside a [RendererClock], the
/// device's otherwise.
DateTime rendererNow(BuildContext context) => RendererClock.maybeOf(context) ?? DateTime.now();

/// "Now" for the static resolver, from the state map it was handed.
DateTime rendererNowFromState(Map<String, dynamic>? state) {
  final ms = state?[kRendererNowKey];
  return ms is int ? DateTime.fromMillisecondsSinceEpoch(ms) : DateTime.now();
}

/// A PHASE TAB DRAWS ITS PHASE'S MOMENT (owner, Sep 24 2026 – WALK-LOG
/// journey 7). The Afterwards tab opened on "30 days until we start" and the
/// RSVP buttons: the tab had the phase's arrangement but today's clock. This
/// is the moment a tab is drawn at, from the event's own `$context.event`
/// ([event]): the day before for Beforehand once that has passed, half an hour
/// in on the day, the day after the last day for Afterwards. Null – the real
/// clock – when [phase] is the one the event is in, when today already sits in
/// it, or when there is no day to measure from (a date still being decided).
DateTime? phaseTabMoment(Map<String, dynamic> event, String phase, DateTime now) {
  if (phase.isEmpty || phase == '${event['phase'] ?? ''}') return null;
  final first = DateTime.tryParse('${event['date'] ?? ''}');
  if (first == null) return null;
  final day = DateTime(first.year, first.month, first.day);
  final lastParsed = DateTime.tryParse('${event['end_date'] ?? ''}');
  final last = lastParsed == null ? day : DateTime(lastParsed.year, lastParsed.month, lastParsed.day);
  final today = DateTime(now.year, now.month, now.day);
  switch (phase) {
    // ON THE DAY, PLANS IS NOW (walk, Journey 15): the editor draws the Plans
    // page, and on the day itself it drew it at yesterday noon – "1 day until
    // doors" 25 minutes before doors, while the page said "Today". The day is
    // part of Plans; only an event that is over goes back to the day before.
    case 'before':
      return !today.isAfter(last) ? null : day.subtract(const Duration(days: 1)).add(const Duration(hours: 12));
    case 'during':
      final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch('${event['start_time'] ?? ''}');
      return m == null
          ? day.add(const Duration(hours: 12))
          : day.add(Duration(hours: int.parse(m.group(1)!), minutes: int.parse(m.group(2)!) + 30));
    case 'after':
      return today.isAfter(last) ? null : last.add(const Duration(days: 1, hours: 12));
  }
  return null;
}

/// The page's state as a phase tab draws it at [at]: a private copy with the
/// event's phase set to [phase] (what the RSVP card reads to stop asking) and
/// the moment under [kRendererNowKey] for `$now`. Never synced.
/// COMPONENT-CONTRACT-PLAN §1 – the state a page TAB draws with: the same
/// state with `$context.event.page` set to that page, which is what picks the
/// page's own screen (Plans, or Memories – the screen "after"). Independent
/// of the clock, so a tab shows its page even when there is no day to move
/// the clock to.
Map<String, dynamic> stateOnPage(Map<String, dynamic> base, String page) {
  final out = Map<String, dynamic>.from(base);
  final ctx = Map<String, dynamic>.from((base[r'$context'] as Map?) ?? const {});
  final ev = Map<String, dynamic>.from((ctx['event'] as Map?) ?? const {});
  ev['page'] = page == 'after' ? 'after' : 'before';
  ctx['event'] = ev;
  out[r'$context'] = ctx;
  return out;
}

Map<String, dynamic> stateAtPhaseMoment(Map<String, dynamic> base, String phase, DateTime at) {
  final out = Map<String, dynamic>.from(base);
  final ctx = Map<String, dynamic>.from((base[r'$context'] as Map?) ?? const {});
  final ev = Map<String, dynamic>.from((ctx['event'] as Map?) ?? const {});
  ev['phase'] = phase;
  ctx['event'] = ev;
  out[r'$context'] = ctx;
  out[kRendererNowKey] = at.millisecondsSinceEpoch;
  return out;
}
