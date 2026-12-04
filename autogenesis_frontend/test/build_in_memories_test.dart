// A RECURRING SERIES ALWAYS HAS A MEMORY (MEMORIES-PLAN §5, owner Sep 16 2026).
//
// While it runs it is on the rail as the live event AND in the memories grid
// from its first closed round, as one tile dated by that round. The defect
// these pin: the grid bucketed by `hasHappened`, which is false for a series
// with a next date ahead, so a weekly never reached the grid until it ended.
//
// Each test can produce the known-bad answer: a running series with rounds
// asserted in memories fails against the old `hasHappened` filter, and the
// rail's own rule is asserted unchanged beside it.

import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';

final today = DateTime(2026, 9, 16);

/// A row in `build_summary`'s own keys, so the fixture is the server's shape.
Build row({
  String lifecycle = 'recurring',
  String? next = '2026-09-17',
  String? end,
  bool ended = false,
  int? roundsClosed,
  String? lastRoundOn,
  bool memoryOnly = false,
}) {
  return Build.fromJson({
    'id': 1,
    'title': 'Thursday Run Club',
    'lifecycle': lifecycle,
    'lifecycle_param': lifecycle == 'recurring' ? 'weekly:thu' : next,
    'lifecycle_next': next,
    'lifecycle_end': end,
    'ended': ended,
    'rounds_closed': roundsClosed,
    'last_round_on': lastRoundOn,
    'memory_only': memoryOnly,
  });
}

void main() {
  group('a running series', () {
    test('parses the closed rounds off the payload', () {
      final b = row(roundsClosed: 3, lastRoundOn: '2026-09-10');
      expect(b.roundsClosed, 3);
      expect(b.lastRoundDate, DateTime(2026, 9, 10));
      expect(b.isRunningSeries, isTrue);
    });

    test('with a closed round is in memories AND still coming on the rail', () {
      final b = row(roundsClosed: 1, lastRoundOn: '2026-09-10');
      expect(b.hasHappened(today), isFalse,
          reason: "the rail's rule is unchanged: it is the live event");
      expect(b.inMemories(today), isTrue,
          reason: 'its closed round is a night that already happened');
    });

    test('with no closed round is nobody\'s memory yet', () {
      expect(row(roundsClosed: 0).inMemories(today), isFalse);
      expect(row().inMemories(today), isFalse,
          reason: 'not measured is not a claim that rounds closed');
    });

    test('is dated by its latest closed round, not its next meeting', () {
      final b = row(roundsClosed: 2, lastRoundOn: '2026-09-10');
      expect(b.pastDay, DateTime(2026, 9, 10));
    });

    test('a memory-only series you left is dated the same way', () {
      final b =
          row(memoryOnly: true, roundsClosed: 2, lastRoundOn: '2026-09-10');
      expect(b.inMemories(today), isTrue);
      expect(b.pastDay, DateTime(2026, 9, 10));
    });
  });

  group('everything else reads exactly as before', () {
    test('an ended series is in memories, dated by its end', () {
      final b = row(
        next: null,
        end: '2026-09-01',
        ended: true,
        roundsClosed: 5,
        lastRoundOn: '2026-08-27',
      );
      expect(b.isRunningSeries, isFalse);
      expect(b.hasHappened(today), isTrue);
      expect(b.inMemories(today), isTrue);
      expect(b.pastDay, DateTime(2026, 9, 1));
    });

    test('a dated event is in memories exactly when it has happened', () {
      final past = row(lifecycle: 'dated', next: '2026-09-10');
      final soon = row(lifecycle: 'dated', next: '2026-09-20');
      expect(past.inMemories(today), past.hasHappened(today));
      expect(past.inMemories(today), isTrue);
      expect(soon.inMemories(today), isFalse);
    });

    test('rounds on a non-series never put it in memories', () {
      final b = row(lifecycle: 'dated', next: '2026-09-20', roundsClosed: 4);
      expect(b.inMemories(today), isFalse);
    });
  });
}
