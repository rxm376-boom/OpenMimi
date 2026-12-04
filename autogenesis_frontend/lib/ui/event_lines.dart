import 'package:flutter/material.dart';

import '../models/build.dart';
import 'memories_grid.dart';

/// AN EVENT'S WHEN, IN WORDS – said one way wherever an event is described.
///
/// The home rail's card (SHELL-PLAN §1) and the screen shown while an event
/// opens (`EventOpening`) both say when it is, and two copies of this
/// wording is how "Sat 4 Oct" and "Saturday, October 4" come to sit a tap
/// apart. Moved here from the rail as it was; every date and cadence is the
/// server's projection (`lifecycle_next`, `last_day`, `lifecycle_label`), so
/// nothing here does calendar arithmetic of its own.
abstract final class EventLines {
  /// The weekday table the rail's spine shouts, so the two cannot name a day
  /// differently.
  static const dows = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  static const _dows = dows;

  static DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  static String _shortDate(DateTime d) => MemoriesGrid.shortDay(d);

  static String when(BuildContext context, Build b, {required bool dayOnSpine, bool weekday = true}) {
    if (b.cancelled) return 'Called off';
    if (b.ended) {
      return b.endDate != null ? 'Ended ${_shortDate(b.endDate!)}' : 'Ended';
    }
    // WHOSE MOVE IT IS, on the only rows on this rail that have an open
    // question on them. The section header says these have no date; the
    // useful half is what would end that, and the row already carries it.
    //
    // `tbd` is a group deciding and its param names WHAT — "dated" means a
    // day is being voted on, "recurring" means a repeating slot is (the two
    // members of Build.tbd_targets, and the same split that decides whether
    // the page owes a DatePoll or an AvailabilityGrid). A shape with a
    // missing parameter is nobody deciding anything yet, so it reads as an
    // unset field, in the same register as "Time not set" below.
    if (b.lifecycle == 'tbd') {
      // ROUND-DAY-PLAN: nobody is voting – the host will say when.
      if (b.dateAnnounced) return 'Date to be announced';
      return deciding(b);
    }

    // ROUND-DAY-PLAN: this round of a series has no day yet. The gutter has
    // said which round; the card says whose move it is.
    if (b.nextDate == null && b.roundEndsDate != null) {
      final t = clock(context, b.startTime);
      final lead = b.dayBy == 'guests' ? 'Voting on the day' : 'Day to be announced';
      return [lead, if (t != null) t].join(' · ');
    }

    final day = b.nextDate;
    final time = clock(context, b.startTime);

    // What this event IS, when the clock has nothing to say: a cadence, a
    // standing page. Named once because both branches below want it.
    //
    // A second arm read "Target <n>" off a `goal`'s param, and went with the
    // shape (UX-AUDIT-9, Sep 20 2026). The bug it was put here to fix — a
    // pledge drive with a date reading "Time not set" — cannot recur: a
    // fundraiser is a dated event now, and a dated event with no hour has
    // always been allowed to say nothing rather than to say that.
    final shape = b.lifecycleLabel;

    if (day != null) {
      final parts = <String>[];
      final last = b.lastDayDate;
      if (last != null) {
        // MULTIDAY-PLAN §2: SEVERAL DAYS say their range, because the gutter
        // can only name the first ("FRI / 3") and "until Sunday" is the half
        // a guest plans around. During the span the count leads – the gutter
        // says TODAY on every one of those days, and "Day 2 of 3" is what
        // tells Saturday from Friday. The count is the server's.
        final n = b.spanDayNumber;
        final of = b.spanDayCount;
        if (n != null && of != null && b.isOnToday(_today)) {
          parts.add('Day $n of $of');
        }
        parts.add(MemoriesGrid.shortRange(day, last, weekdays: true));
        // The clock is the FIRST day's start. From day two on it is not when
        // anything starts, so it stops being said.
        if (time != null && (n == null || n <= 1)) parts.add(time);
      } else {
        if (!dayOnSpine) {
          parts.add(dayWord(day));
        } else if (shape == null && weekday) {
          // The date block says the date; the weekday is said here ("Fri ·
          // 7:00 PM"). A repeat's cadence already names its day, so not twice.
          final dow = _dows[day.weekday - 1];
          parts.add('${dow[0]}${dow.substring(1).toLowerCase()}');
          // The weekday must not hide the unset hour: "Sat · time not set",
          // a real state the host can fix (the desk says so too).
          if (time == null) parts.add('time not set');
        }
        if (time != null) parts.add(time);
      }
      // A repeat carries its cadence here even when the spine has placed the
      // next one: "the 18th" and "every Thursday" are different facts, and
      // the second is the one that tells you what kind of thing this is.
      if (shape != null) parts.add(shape);
      if (parts.isNotEmpty) return parts.join(' · ');
      // A DATED event with no hour is a real state a host can fix, and the
      // desk says so too. Only a shape that has a day is asked for a time.
      return 'Time not set';
    }

    if (shape != null) return shape;

    // NO DAY, AND NOT A SHAPE THAT MEANS IT — the rows in the undated section
    // whose parameter is simply missing. "Any time" was what they all read
    // before, and on a band practice with no night picked it was a claim
    // ("turn up whenever") rather than the truth ("nobody has said when").
    // The register is the one "Time not set" already set: an unset field, on
    // an event whose shape says it wants one.
    if (b.lifecycle == 'dated') return 'Date not set';
    if (b.lifecycle == 'recurring') return 'Day not set';

    // Pre-pivot builds have no shape at all and never wanted a date. They
    // dock under TODAY and "Any time" is exactly right for them.
    return 'Any time';
  }

  /// WHAT WOULD END THE WAIT, on an event that is still deciding its date.
  ///
  /// These are the only rows on the rail with an open question on them, and
  /// the section header has already said they have no date — so the line's
  /// job is not to repeat the state but to say whether it is MOVING, which is
  /// the thing a host would otherwise open the event to find out.
  ///
  /// Four states, each earning its own sentence:
  ///
  ///   nothing to answer on  the page carries no DatePoll and no availability
  ///                         grid, so nobody CAN answer. The desk offers the
  ///                         card that adds one; this is the same fact on the
  ///                         rail, where it is actually seen.
  ///   nobody yet            the shape line. "0 of 6" is noise — it says the
  ///                         same thing at twice the width.
  ///   some                  the count. The one fact that says whether this
  ///                         is stalled or nearly done.
  ///   everybody             READY TO PICK, which is the state the whole
  ///                         section exists to reach and the only one that
  ///                         asks the host for something.
  ///
  /// Every number here is server-projected and measured once
  /// (`Autogenesis.Scheduling`). A null `scheduling` means NOT MEASURED — a
  /// single-build refresh carries no aggregates — and must not be read as a
  /// zero, which is why the fallback is the shape line rather than "nobody
  /// has answered".
  static String deciding(Build b) {
    // `tbd_target` server-side: which question is open. The default is a
    // single day, matching Build.tbd_target/1 so both engines read a
    // param-less tbd event exactly as it was read before the param existed.
    final shape =
        b.lifecycleParam == 'recurring' ? 'Picking a day' : 'Picking a date';

    if (b.scheduling == null) return shape;
    if (b.schedulingInstrument == null) return 'Nothing to answer yet';

    final answered = b.schedulingAnswered;
    final roster = b.schedulingRoster;
    if (answered == 0) return shape;

    // A roster of one is the host alone, and "1 of 1 answered · ready to
    // pick" on an event nobody has been invited to is the rail congratulating
    // somebody for voting with themselves. Below two people there is no
    // comparison worth drawing, so the line just counts.
    if (roster < 2) return '$answered answered';
    if (answered >= roster) return 'Ready to pick';
    return '$answered of $roster answered';
  }

  /// "7:30 PM" from the stored "HH:MM", in the VIEWER's clock format — the
  /// stored value is the organizer's local wall time (the same string the
  /// calendar file reads), so it is a label to render, never an instant to
  /// convert. A 24-hour locale gets 19:30 from the same row.
  static String? clock(BuildContext context, String? hhmm) {
    if (hhmm == null) return null;
    final parts = hhmm.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return TimeOfDay(hour: h, minute: m).format(context);
  }

  /// "Today" / "Tomorrow" / "Sat 20 Sep" — only ever used where the spine is
  /// not already saying it. Titlecased off the same month and weekday tables
  /// the gutter shouts, so the two cannot name a day differently.
  static String dayWord(DateTime d) {
    final today = _today;
    final day = DateTime(d.year, d.month, d.day);
    final delta = day.difference(today).inDays;
    if (delta == 0) return 'Today';
    if (delta == 1) return 'Tomorrow';
    final dow = _dows[day.weekday - 1];
    return '${dow[0]}${dow.substring(1).toLowerCase()} ${_shortDate(day)}';
  }
}
