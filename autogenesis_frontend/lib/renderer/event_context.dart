// lib/renderer/event_context.dart
//
// `$context.event` — THE ONE BUILDER, and the reason it is its own file.
//
// The organizer's declared facts as a page reads them. Two engines resolve
// them and they must agree key for key: the server's
// `Autogenesis.EventContext.for_build/2` and this. There is a DRIFT GUARD
// between the two (server keys must be a subset of the client's) and it has
// already caught a real miss, so a THIRD copy is the one thing this file
// exists to prevent — which is exactly what a live template preview needed to
// build one of.
//
// It takes plain maps rather than a channel: `details` is the gated details
// payload, `build` the build row, `ast` the tree (only `epochs` is read). A
// live preview hands it a details map assembled from a form and a build map
// with a title and a time shape, and gets back the same vocabulary a real
// event resolves against.
//
// MOVED VERBATIM out of `BuildChannelService.eventContext`, which now
// delegates. Every comment in it is the reason a key is shaped the way it is;
// none of it was rewritten in the move.

import 'state_resolver.dart' show Formatters;

Map<String, dynamic> eventContextFrom({
Map<String, dynamic> details = const {},
Map<String, dynamic>? build,
Map<String, dynamic>? ast,
}) {
  final d = details;
  final loc = d['location'] is Map ? normalizeContextMap(d['location']) : const <String, dynamic>{};
  final venue = '${loc['name'] ?? ''}';
  final address = '${loc['address'] ?? ''}';
  final lat = loc['lat'], lon = loc['lon'];
  final hasPin = lat is num && lon is num;
  // ROUNDS-PLAN §1: `date` is the NEXT occurrence for every shape (the
  // server's one projection — a series' coming meeting, moved or not;
  // it used to be the cadence string, which no Countdown could read).
  final lifecycle = build?['lifecycle']?.toString() ?? '';
  final next = build?['lifecycle_next']?.toString() ?? '';
  final param = build?['lifecycle_param']?.toString() ?? '';
  final date = next.isNotEmpty
      ? next
      : lifecycle == 'dated' && DateTime.tryParse(param) != null
          ? param
          : '';
  final round = build?['round'];
  // MULTIDAY-PLAN §3: the last day of an event that runs several days. The
  // build payload's `last_day` is the server's own `Occurrence.last_day_iso`
  // (nil on one day, and nil unless it lands after the first day), so this
  // reads it rather than re-deciding it from `lifecycle_end`.
  final lastDay = build?['last_day']?.toString() ?? '';
  return {
    'title': build?['title']?.toString() ?? '',
    'lifecycle': lifecycle,
    'date': date,
    // "" on a one-day event, the ISO last day otherwise – and `days`, how
    // many days it runs (1 on one day), the server's `span_length || 1`.
    'end_date': lastDay,
    'days': spanDays(date, lastDay),
    // WHICH DAY OF THE SPAN TODAY IS, exactly as the SERVER counted it in the
    // event's own day (`span_day` = [n, of]); 0 outside the span, and on a
    // one-day event. Read, never recomputed: a second reading off the device's
    // clock is what had the home rail saying "Day 2 of 3" while the event's
    // own page said "Day 1 of 3", every evening west of Greenwich.
    'day_number': switch (build?['span_day']) {
      [final n, ...] when n is num => n.toInt(),
      _ => 0,
    },
    // Was server-only, with an exception written into the drift guard to say
    // so ("the client reads the cost as one formatted string"). A bare
    // "| currency" pipe now formats in the event's own currency, so the
    // client needs the fact and the exception is gone.
    'currency': (d['cost_currency'] ?? '').toString(),
    'cadence': build?['lifecycle_label']?.toString() ?? '',
    'next_is_override': build?['next_is_override'] == true,
    'next_date': build?['next_date']?.toString() ?? '',
    // ROUND-DAY-PLAN: who picks a day that is not fixed ('guests' | 'host',
    // '' when the day is fixed) and what is still to be announced ('week' |
    // 'month' for a series' open round, 'date' for a one-off, '' otherwise).
    // The server's projection, read – never worked out here.
    'day_by': build?['day_by']?.toString() ?? '',
    'day_tba': build?['day_tba']?.toString() ?? '',
    // The open round's day by its own window – "this month's day",
    // "November's day" (walk, Journey 16) – '' with none.
    'round_day': build?['round_day']?.toString() ?? '',
    'round': round is int ? round : 1,
    // The record has something in it – a called-off night takes no round
    // number, so `round` alone cannot say (WALK, Sep 23 2026).
    'has_past_rounds': build?['has_past_rounds'] == true,
    'round_label': build?['round_label']?.toString() ?? 'Round',
    'round_reset': d['round_reset']?.toString() ?? 'next_day',
    // Where the event is in its own life ('before' | 'during' | 'after') –
    // for words, such as a shell's "It's today" – and which of its two PAGES
    // shows ('before' | 'after'; COMPONENT-CONTRACT-PLAN §1). Both server-set.
    'phase': build?['page_phase']?.toString() ?? '',
    'page': build?['page']?.toString() ?? '',
    // OCCASION-PLAN §1: what the platform reads each section as ABOUT
    // (location | transport | schedule | food | stuff | money | people |
    // memories | updates), keyed by nid and absent for sections that
    // resolve to nothing. A declared `role` on the Section wins; inference
    // only speaks when the section's contents are unambiguous. Drives the
    // page's jump bar.
    'section_roles': build?['section_roles'] is Map
        ? normalizeContextMap(build!['section_roles'])
        : const <String, dynamic>{},
    // SKELETON §2: the occasion's shape (gathering | series | trip | drive
    // | day_of | decision). Server-derived, falling back to the shape the
    // time shape implies, so a pre-pivot page still reads as something.
    'archetype': d['archetype']?.toString() ?? '',
    // CARE-PLAN §2a: where it happens (outdoor | indoor | mixed | unknown).
    // Server-side EventContext projects it too, and a page reads one
    // doctrine — a key on one side only is how "$context.event.x" comes to
    // work in the UI and read nil in an action.
    'setting': d['setting']?.toString() ?? 'unknown',
    // VIRTUAL-PLAN §1: where the ATTENDEES are (in_person | virtual |
    // hybrid), '' when the host has not said. THAT an event is online is
    // not a secret — it is how somebody decides whether they can come.
    'channel': d['channel']?.toString() ?? '',
    // The link, and it is the door key. The server has ALREADY narrowed
    // it for this viewer through Autogenesis.Channel — a gate the address
    // does not have, since an admitted viewer still has to have answered —
    // so this reads whatever the gated `details` payload carries and never
    // reconstructs it. `join_locked` says why it is empty: 'rsvp' (answer
    // first), 'reveal' (not yet), or the rung's own name.
    'join_url': d['join_url']?.toString() ?? '',
    // CALLS-PLAN §2.5: which service the call is on ("Zoom", "" when unknown).
    // A guest's join_url is their own Mimi address now, so the card cannot
    // read the service off it; the server names it, ungated.
    'join_service': d['join_service']?.toString() ?? '',
    'join_locked': d['join_locked']?.toString() ?? '',
    // SETTINGS-PLAN §4: how the event takes money ('chip_in' or '') and
    // whether a guest's spot waits for it – the RSVP's Chip in button reads
    // these, mirroring EventContext on the server.
    'payment': d['payment']?.toString() ?? '',
    'payment_required': d['payment_required'] == true,
    // Whether this event has rounds (the NextUp block shows the round line
    // + "Start next round" only then). UX-AUDIT-3 H2: every recurring event
    // does, whatever its page declares – the platform's half of a round
    // (answers, check-ins, the round number) is the platform's
    // (`Epochs.has_rounds?/1` on the server).
    'has_epochs': lifecycle == 'recurring' || ast?['epochs'] is Map || ast?['epochs'] is List,
    // UX-AUDIT H1: date + time + cadence as the one line a guest reads,
    // composed by the server ("Saturday, Oct 12 · 7 PM") so no page does
    // date or cadence arithmetic and every surface says the same thing.
    // UX-AUDIT-2 M2: and, for an online event, the time in THIS viewer's own
    // clock when it differs ("Thursday · 7 PM CDT · 1 AM for you").
    'when': viewerWhen(
      d['when_phrase']?.toString() ?? '',
      d['starts_at']?.toString() ?? '',
      d['start_time']?.toString() ?? '',
      DateTime.tryParse(date),
    ),
    // The next start as an instant (ISO, UTC) when the event has a clock – ''
    // for a floating time. The Join card measures "Happening now" against it.
    'starts_at': d['starts_at']?.toString() ?? '',
    // MANUAL-LIFECYCLE-AUDIT F13 (Journey 73): the next one's day and both
    // ends in THIS viewer's clock, beside the host's – read by NextUp. Empty
    // when the viewer's clock says what the host's does.
    ...viewerClock(
      d['starts_at']?.toString() ?? '',
      date,
      d['start_time']?.toString() ?? '',
      d['end_time']?.toString() ?? '',
      d['time_zone']?.toString() ?? '',
    ),
    'start_time': d['start_time']?.toString() ?? '',
    'end_time': d['end_time']?.toString() ?? '',
    'venue': venue,
    'address': address,
    'lat': hasPin ? lat : null,
    'lon': hasPin ? lon : null,
    'markers': (address.isEmpty && !hasPin)
        ? const <Map<String, dynamic>>[]
        : [
            {
              'label': venue.isEmpty ? address : venue,
              if (address.isNotEmpty) 'address': address,
              if (hasPin) 'lat': lat,
              if (hasPin) 'lng': lon,
            }
          ],
    'cost': d['cost_per_person']?.toString() ?? '',
    'capacity': d['capacity'],
    'rsvp_deadline': d['rsvp_deadline']?.toString() ?? '',
    // THE FLOOR, already rendered in the event's units by the server
    // ("10 people", "GBP 800") — the client never formats it, because whether
    // this event counts people or money is the outcome kind's business.
    'floor': d['outcome_floor_phrase']?.toString() ?? '',
    // How to get in once you are there — the wifi password, the gate code,
    // which entrance. Behind the SAME gate as the street, blanked by
    // GuestPrivacy for a viewer it does not admit, so a page binds it and
    // never keeps its own copy.
    'arrival_note': d['arrival_note']?.toString() ?? '',
    // "rsvp" | "approval" | "reveal" while the gate withholds the address; ""
    // once admitted.
    'locked': d['locked']?.toString() ?? '',
    // UX-AUDIT M4: WHEN a held-back address opens (an ISO instant), and the
    // one line that says why it is held and what unlocks it. The gate always
    // sent both; nothing drew them, so a secret-location night looked like an
    // event with no address. Formatted HERE, in the viewer's own clock — the
    // reveal is an instant, and "6 PM" is only true in somebody's time zone.
    'reveal_at': d['reveal_at']?.toString() ?? '',
    'locked_line': lockedLine(
      d['locked']?.toString() ?? '',
      d['reveal_at']?.toString() ?? '',
    ),
  };
}

/// MULTIDAY-PLAN §3 — `$context.event.days`: first day to last, inclusive; 1
/// when there is no last day or it does not land after the first (the server
/// never sends one that does not, and this must not invent a span it would
/// not). Counted on UTC calendar days so a daylight-saving change inside the
/// span cannot shave one off. Public so a test can pin it.
int spanDays(String first, String last) {
  final a = DateTime.tryParse(first);
  final b = DateTime.tryParse(last);
  if (a == null || b == null) return 1;
  final n = DateTime.utc(b.year, b.month, b.day)
          .difference(DateTime.utc(a.year, a.month, a.day))
          .inDays +
      1;
  return n > 1 ? n : 1;
}

/// UX-AUDIT-2 M2 — THE TIME IN THE VIEWER'S CLOCK, WHEN IT IS DIFFERENT.
///
/// `startsAt` is the server's instant for an event with a declared clock
/// (online or hybrid, with a zone). When this device's wall time for that
/// instant is not the host's `startTime` on the same day, the line says so:
/// "· 1 AM for you", and the day too when it lands on another one ("· Fri
/// 1 AM for you"). Everything else – in-person, floating, same zone – reads
/// exactly what the server wrote. Public so a test can pin it with a clock.
String viewerWhen(String when, String startsAt, String startTime, DateTime? eventDay) {
  if (when.isEmpty) return when;
  final at = DateTime.tryParse(startsAt);
  if (at == null) return when;
  final local = at.toLocal();
  final parts = startTime.trim().split(':');
  final h = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
  final m = parts.length > 1 ? int.tryParse(parts[1]) : null;
  final sameDay = eventDay == null ||
      (local.year == eventDay.year && local.month == eventDay.month && local.day == eventDay.day);
  if (sameDay && h == local.hour && m == local.minute) return when;

  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final suffix = local.hour >= 12 ? 'PM' : 'AM';
  final clock = local.minute == 0 ? '$hour12 $suffix' : '$hour12:${local.minute.toString().padLeft(2, '0')} $suffix';
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final day = sameDay ? '' : '${days[local.weekday - 1]} ';
  return '$when · $day$clock for you';
}

/// MANUAL-LIFECYCLE-AUDIT F13 (Journey 73) — THE NEXT ONE IN THE VIEWER'S
/// CLOCK. A London guest of a 6 PM Chicago writing club read "Sun, Nov 1 ·
/// 6 PM–7:15 PM" on the date card, while their calendar rightly said Monday
/// at midnight. From the server's start instant: the viewer's own day
/// (`viewer_date`, ISO), both ends on their clock (`viewer_start`,
/// `viewer_end`, "HH:mm"), and the host's start as a reference
/// (`host_clock`, "6 PM in Chicago"). Empty when the viewer's clock agrees
/// with the host's, or the event has no clock. Public so a test can pin it.
Map<String, String> viewerClock(String startsAt, String date, String startTime, String endTime, String zone) {
  final at = DateTime.tryParse(startsAt);
  final hm = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(startTime.trim());
  if (at == null || hm == null) return const {};
  final local = at.toLocal();
  final h = int.parse(hm.group(1)!);
  final m = int.parse(hm.group(2)!);
  final day = DateTime.tryParse(date);
  final sameDay = day == null || (local.year == day.year && local.month == day.month && local.day == day.day);
  if (sameDay && local.hour == h && local.minute == m) return const {};

  String two(int n) => n.toString().padLeft(2, '0');
  String hhmm(DateTime t) => '${two(t.hour)}:${two(t.minute)}';
  String clock(int hour, int minute) {
    final h12 = hour % 12 == 0 ? 12 : hour % 12;
    final suffix = hour >= 12 ? 'PM' : 'AM';
    return minute == 0 ? '$h12 $suffix' : '$h12:${two(minute)} $suffix';
  }

  final out = <String, String>{
    'viewer_date': '${local.year}-${two(local.month)}-${two(local.day)}',
    'viewer_start': hhmm(local),
  };
  final em = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(endTime.trim());
  if (em != null) {
    // The length on the host's clock, past midnight when the end reads
    // earlier than the start.
    var mins = int.parse(em.group(1)!) * 60 + int.parse(em.group(2)!) - (h * 60 + m);
    if (mins <= 0) mins += 24 * 60;
    out['viewer_end'] = hhmm(local.add(Duration(minutes: mins)));
  }
  final city = zone.trim().isEmpty ? '' : zone.trim().split('/').last.replaceAll('_', ' ');
  out['host_clock'] = city.isEmpty ? "${clock(h, m)} the host's time" : '${clock(h, m)} in $city';
  return out;
}

/// "The address shows once you answer." / "…once the host lets you in." /
/// "The address shows Sat, Oct 12 at 6:00 PM." — "" when nothing is held.
/// Public so the guest screen and the tests read the same sentence.
String lockedLine(String locked, String revealAt) {
  switch (locked) {
    case 'rsvp':
      return 'The address shows once you answer.';
    case 'approval':
      return 'The address shows once the host lets you in.';
    case 'reveal':
      if (DateTime.tryParse(revealAt) == null) {
        return 'The address shows closer to the time.';
      }
      final day = Formatters.apply(revealAt, 'date:weekday_date');
      final time = Formatters.apply(revealAt, 'date:time');
      return 'The address shows $day at $time.';
    default:
      return '';
  }
}

/// The service's own `_normalizeMap`, moved with the function that needs it:
/// channel payloads arrive as `Map<dynamic, dynamic>` and every nested read
/// here assumes string keys.
Map<String, dynamic> normalizeContextMap(dynamic input) {
  if (input == null) return {};
  if (input is! Map) return {};
  return input.map((k, v) => MapEntry(k.toString(), _normalizeContextValue(v)));
}

dynamic _normalizeContextValue(dynamic value) {
  if (value is Map) return normalizeContextMap(value);
  if (value is List) return value.map(_normalizeContextValue).toList();
  return value;
}
