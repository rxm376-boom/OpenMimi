// THE RAIL'S PLACEMENT RULE, for the rows that have no date.
//
// The defect these pin: a template cloned without a weekday landed with a
// shape and no parameter, the rail's `else` branch swept it onto the STANDING
// shelf, and the first row of that shelf wears the TODAY label. A band
// practice with no night picked yet read as happening today.
//
// Each test below can produce that known-bad answer — the first one IS it,
// asserted the other way round — so a green run here means the buckets are
// being chosen, not that the rail failed to draw.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/rail_occasion.dart';
import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart';

import 'support/real_fonts.dart';

/// A rail row as the SERIALIZER sends it — `build_summary`'s own keys, so a
/// fixture cannot drift into a shape the server never produces.
Build row(
  int id,
  String title, {
  String? lifecycle,
  String? lifecycleParam,
  String? lifecycleNext,
  String? lifecycleLabel,
  Map<String, dynamic>? scheduling,
  bool firstInvite = false,
  String role = "owner",
}) {
  return Build.fromJson({
    'id': id,
    'title': title,
    'role': role,
    'offer_first_invite': firstInvite,
    // LOAD-BEARING. `Build.isGenerating` falls back to "rawCode is empty" when
    // `status` is absent, so a fixture that omits it is an IN-FLIGHT row — it
    // never reaches the date rules at all, and every assertion below passes or
    // fails for the wrong reason. Cost a run.
    'status': 'ready',
    'lifecycle': lifecycle,
    'lifecycle_param': lifecycleParam,
    'lifecycle_next': lifecycleNext,
    'lifecycle_label': lifecycleLabel,
    'scheduling': scheduling,
  });
}

/// The scheduling payload as `Autogenesis.Scheduling` projects it. Spelled out
/// here rather than defaulted, because the difference between "no instrument"
/// and "not measured" is the whole point of two of the tests below.
Map<String, dynamic> sched({
  String? instrument,
  int answered = 0,
  int roster = 0,
}) =>
    {'instrument': instrument, 'answered': answered, 'roster': roster};

Future<void> pumpRail(WidgetTester tester, List<Build> builds) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: EventRail(
          builds: builds,
          onOpen: (_) {},
          onCreate: () {},
          showCreate: false,
        ),
      ),
    ),
  );
  await tester.pump();
}

String isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

// DRAFT A (owner, Sep 24 2026): the first event is the LEAD card, which says
// its day above its title ("Today", "No date yet"); every other event is a
// row of the Later card, which says it in its date block ("TODAY", "NO
// DATE"). The spine and the one "NO DATE YET" header are gone, so these say
// the same things about the same buckets in the new words.
const _undatedRow = 'NO\nDATE';

void main() {
  setUpAll(loadRealFonts);
  testWidgets('a new account gets the first event card above its suggested occasions', (tester) async {
    var creations = 0;
    final occasion = RailOccasion(
      key: 'gift-exchange', label: 'Secret Santa', slug: 'gift-exchange', icon: '🎁',
      date: isoDay(DateTime.now().add(const Duration(days: 10))),
    );
    Future<void> show({required bool loaded, List<Build> builds = const []}) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: EventRail(
        builds: builds,
        hasBuildList: loaded,
        occasions: [occasion],
        onOpen: (_) {},
        onCreate: () => creations++,
        showCreate: false,
      ))));
      await tester.pump();
    }
    await show(loaded: false);
    expect(find.text('Your first event'), findsNothing);
    await show(loaded: true);
    expect(tester.getTopLeft(find.text('Your first event')).dy, lessThan(tester.getTopLeft(find.text('Try a template')).dy));
    expect(find.text('Secret Santa'), findsOneWidget);
    expect(find.text('Later'), findsNothing);
    expect(find.widgetWithText(MimiPill, 'Create an event'), findsOneWidget);
    await tester.tap(find.text('Create an event'));
    expect(creations, 1);
    await show(loaded: true, builds: [row(7, 'Bowling Night', lifecycle: 'tbd')]);
    expect(find.text('Your first event'), findsNothing);
    expect(find.text('Bowling Night'), findsOneWidget);
  });

  for (final wide in [false, true]) {
    testWidgets('Share is at the top right and opens the right invite (wide=$wide)', (tester) async {
      tester.view.devicePixelRatio = 1;
      final width = wide ? 900.0 : 320.0;
      tester.view.physicalSize = Size(width, 1100);
      addTearDown(tester.view.reset);
      final today = DateTime.now();
      String date(int days) => isoDay(today.add(Duration(days: days)));
      final invites = <int>[];
      final opened = <int>[];
      final started = <String>[];
      final events = [
        Build.fromJson({'id': 30, 'title': 'Taco Night', 'status': 'generating', 'role': 'owner'}),
        row(31, 'Bowling Night', lifecycle: 'dated', lifecycleNext: date(1), firstInvite: true),
        row(32, 'Dinner', lifecycle: 'dated', lifecycleNext: date(2), firstInvite: true),
        row(33, 'Cookout', lifecycle: 'dated', lifecycleNext: date(3)),
        row(34, 'Game night', lifecycle: 'dated', lifecycleNext: date(4), role: 'guest', firstInvite: true),
      ];
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: EventRail(
        builds: events, wide: wide, unreadFor: (b) => b.id == 31 ? 12 : 0, onCreate: () {}, showCreate: false,
        occasions: [RailOccasion(key: 'gifts', label: 'Secret Santa', slug: 'gifts', icon: '🎁', date: date(1))],
        onOpen: (b) => opened.add(b.id), onShareInvite: (b) => invites.add(b.id),
        onStartOccasion: (o) => started.add(o.slug),
      ))));
      await tester.pump();
      final share = find.widgetWithText(MimiPill, 'Share');
      expect(share, findsNWidgets(2));
      final lead = tester.getRect(share.first);
      final later = tester.getRect(share.last);
      final card = tester.getRect(find.ancestor(of: find.text('Bowling Night'), matching: find.byType(AnimatedContainer)).first);
      final building = tester.getRect(find.ancestor(of: find.text('Taco Night'), matching: find.byType(InkWell)).first);
      expect(building.left, card.left);
      expect(building.right, card.right);
      expect(lead.right, inInclusiveRange(card.right - 30, card.right));
      expect(lead.bottom, lessThanOrEqualTo(tester.getTopLeft(find.text('Bowling Night')).dy));
      expect(tester.getTopRight(find.text('9+')).dx, lessThan(lead.left));
      expect(later.right, inInclusiveRange(card.right - 30, card.right));
      expect(later.center.dy, closeTo(tester.getCenter(find.text('Dinner')).dy, 1));
      await tester.tap(share.first);
      await tester.tap(share.last);
      expect(invites, [31, 32]);
      expect(opened, isEmpty);
      expect(tester.getTopLeft(find.text('Game night')).dy, lessThan(tester.getTopLeft(find.text('Try a template')).dy));
      expect(tester.getTopLeft(find.text('Later')).dy, lessThan(tester.getTopLeft(find.text('Dinner')).dy));
      await tester.ensureVisible(find.text('Secret Santa'));
      await tester.tap(find.text('Secret Santa'));
      expect(started, ['gifts']);
      expect(tester.takeException(), isNull);
    });
  }

  final today = DateTime.now();

  group('no date yet', () {
    testWidgets('the fixture reaches the date rules at all', (tester) async {
      // THE NEGATIVE CONTROL. Every assertion in this file is about which
      // BUCKET a row lands in, and an in-flight row is drawn before any of
      // them are consulted — so a fixture that looks unfinished would let the
      // whole file pass while testing nothing. Prove a row draws as a row.
      await pumpRail(tester, [row(1, 'Band Practice', lifecycle: 'tbd')]);

      // Its when-line is drawn only for a READY row – an in-flight one says
      // it is being built instead.
      expect(find.text('Picking a date'), findsOneWidget);
    });

    testWidgets('a series still picking its day is NOT labelled TODAY',
        (tester) async {
      // The reported case, after the server fix: the clone settles to
      // tbd/recurring rather than a cadence-less recurring.
      await pumpRail(tester, [
        row(1, 'Band Practice', lifecycle: 'tbd', lifecycleParam: 'recurring'),
      ]);

      expect(find.text('TODAY'), findsNothing);
      expect(find.text('Today'), findsNothing);
      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Picking a day'), findsOneWidget);
    });

    testWidgets('a tbd event deciding a single day says so', (tester) async {
      await pumpRail(tester, [
        row(1, 'Dinner', lifecycle: 'tbd', lifecycleParam: 'dated'),
      ]);

      expect(find.text('Picking a date'), findsOneWidget);
    });

    testWidgets('a tbd event with no target defaults to deciding a date',
        (tester) async {
      // Mirrors Build.tbd_target/1 server-side, which defaults to "dated" so
      // every tbd event that shipped before the param carried anything reads
      // exactly as it did.
      await pumpRail(tester, [row(1, 'Dinner', lifecycle: 'tbd')]);

      expect(find.text('Picking a date'), findsOneWidget);
    });

    testWidgets('a dated event with no day is an unset field, not a claim',
        (tester) async {
      // `Reuse.fork` creates exactly this on purpose. It must leave the dock,
      // and it must not read as "turn up whenever".
      await pumpRail(tester, [row(1, 'Friendsgiving', lifecycle: 'dated')]);

      expect(find.text('TODAY'), findsNothing);
      expect(find.text('Today'), findsNothing);
      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Date not set'), findsOneWidget);
      expect(find.text('Any time'), findsNothing);
    });

    testWidgets('a legacy cadence-less recurring says the day is unset',
        (tester) async {
      // No creation door writes this any more (Build.settle_declaration), but
      // rows written before it exist and must still place.
      await pumpRail(tester, [row(1, 'Book Club', lifecycle: 'recurring')]);

      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Day not set'), findsOneWidget);
    });

    testWidgets('the first leads saying "No date yet"; each of the rest says it in its date block', (tester) async {
      await pumpRail(tester, [
        row(1, 'Band Practice', lifecycle: 'tbd', lifecycleParam: 'recurring'),
        row(2, 'Dinner', lifecycle: 'tbd', lifecycleParam: 'dated'),
        row(3, 'Friendsgiving', lifecycle: 'dated'),
      ]);

      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text(_undatedRow), findsNWidgets(2));
      expect(find.text('TODAY'), findsNothing);
      // And the retired per-row gutter label is gone from all three.
      expect(find.text('DATE\nTBD'), findsNothing);
    });
  });

  group('how the decision is going', () {
    // SHELL-PLAN §5. Four states, and the two that look alike are the ones
    // worth pinning: a page with NO instrument (nobody can answer) against a
    // payload that measured NOTHING (a single-build refresh). A card that
    // read the second as the first would tell a host to add a poll they
    // already have.

    testWidgets('no instrument on the page says so', (tester) async {
      await pumpRail(tester, [
        row(1, 'Book Club',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: null, roster: 6)),
      ]);

      expect(find.text('Nothing to answer yet'), findsOneWidget);
    });

    testWidgets('an instrument nobody has used keeps the shape line',
        (tester) async {
      // "0 of 6 answered" says the same thing at twice the width.
      await pumpRail(tester, [
        row(1, 'Band Practice',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: 'slot_grid', answered: 0, roster: 6)),
      ]);

      expect(find.text('Picking a day'), findsOneWidget);
    });

    testWidgets('partway through, the card counts', (tester) async {
      await pumpRail(tester, [
        row(1, 'Band Practice',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: 'slot_grid', answered: 3, roster: 6)),
      ]);

      expect(find.text('3 of 6 answered'), findsOneWidget);
    });

    testWidgets('everybody in reads READY TO PICK', (tester) async {
      // The state the whole section exists to reach, and the only line here
      // that asks the host for something.
      await pumpRail(tester, [
        row(1, 'Band Practice',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: 'slot_grid', answered: 6, roster: 6)),
      ]);

      expect(find.text('Ready to pick'), findsOneWidget);
    });

    testWidgets('more answers than roster still reads ready, never over',
        (tester) async {
      // A guest can answer and then leave, so answered CAN exceed the
      // current roster. "7 of 6 answered" is the arithmetic showing through.
      await pumpRail(tester, [
        row(1, 'Band Practice',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: 'slot_grid', answered: 7, roster: 6)),
      ]);

      expect(find.text('Ready to pick'), findsOneWidget);
      expect(find.text('7 of 6 answered'), findsNothing);
    });

    testWidgets('a roster of one does not congratulate the host for voting',
        (tester) async {
      await pumpRail(tester, [
        row(1, 'Band Practice',
            lifecycle: 'tbd',
            lifecycleParam: 'recurring',
            scheduling: sched(instrument: 'slot_grid', answered: 1, roster: 1)),
      ]);

      expect(find.text('Ready to pick'), findsNothing);
      expect(find.text('1 answered'), findsOneWidget);
    });

    testWidgets('NOT MEASURED falls back to the shape line, never to zero',
        (tester) async {
      // A single-build refresh (a rename, a visibility change) carries no
      // aggregates. Reading that as "no instrument" would put "Nothing to
      // answer yet" on an event whose poll is sitting right there.
      await pumpRail(tester, [
        row(1, 'Band Practice', lifecycle: 'tbd', lifecycleParam: 'recurring'),
      ]);

      expect(find.text('Picking a day'), findsOneWidget);
      expect(find.text('Nothing to answer yet'), findsNothing);
    });

    testWidgets('the count does not leak onto a dated row', (tester) async {
      await pumpRail(tester, [
        row(1, 'Friendsgiving',
            lifecycle: 'dated',
            scheduling: sched(instrument: 'date_poll', answered: 3, roster: 6)),
      ]);

      expect(find.text('Date not set'), findsOneWidget);
      expect(find.text('3 of 6 answered'), findsNothing);
    });
  });

  group('the standing dock keeps what it is for', () {
    // THE `ongoing` ROW WENT WITH THE SHAPE (AFTER-PLAN, Sep 17 2026). Two
    // tests replace it, because the removal has two populations and they must
    // land in the same place: what the migration WRITES (a recurring event
    // with no cadence) and what an unmigrated row still CARRIES (the retired
    // string itself). Both have no next date and neither is standing, so both
    // fall to NO DATE YET — which is the honest reading: a repeat with no
    // rhythm is an event waiting on a fact only its host can give it. The
    // failure this guards is the opposite one, where such a row matches
    // nothing and leaves the rail altogether.
    testWidgets('a repeat with no cadence reads as undated, not standing',
        (tester) async {
      await pumpRail(tester, [row(1, 'Dog Meals', lifecycle: 'recurring')]);

      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Dog Meals'), findsOneWidget);
      expect(find.text('Always on'), findsNothing);
    });

    testWidgets('and so does a row still carrying the retired shape',
        (tester) async {
      await pumpRail(tester, [row(1, 'Dog Meals', lifecycle: 'ongoing')]);

      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Dog Meals'), findsOneWidget);
      expect(find.text('Always on'), findsNothing);
    });

    // `goal` joined `ongoing` as a retired shape on Sep 20 2026 (UX-AUDIT-9),
    // so a row still carrying one reads the same way the test above asserts:
    // undated, not standing. It used to dock under TODAY, which was the rail
    // saying "running now, and every day" about an event with no day at all.
    testWidgets('and so does a row still carrying the other retired shape',
        (tester) async {
      await pumpRail(tester, [row(1, 'Roof Fund', lifecycle: 'goal')]);

      expect(find.text('No date yet'), findsOneWidget);
      expect(find.text('Roof Fund'), findsOneWidget);
    });

    testWidgets('a pre-pivot build with no shape at all still docks',
        (tester) async {
      await pumpRail(tester, [row(1, 'Old Planner')]);

      // A standing page is part of today: the lead says "Today".
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('No date yet'), findsNothing);
      expect(find.text('Any time'), findsOneWidget);
    });
  });

  group('the two blocks together', () {
    testWidgets('TODAY labels the dated row and the undated block follows',
        (tester) async {
      await pumpRail(tester, [
        row(1, 'Taco Night', lifecycle: 'dated', lifecycleNext: isoDay(today)),
        row(2, 'Dog Meals', lifecycle: 'ongoing'),
        row(3, 'Band Practice',
            lifecycle: 'tbd', lifecycleParam: 'recurring'),
      ]);

      // Taco Night leads ("Today"); the two with no date follow in the
      // Later card, each saying so.
      expect(find.text('Today'), findsOneWidget);
      expect(find.text(_undatedRow), findsNWidgets(2));

      // ORDER, which is the whole argument for the section being at the foot:
      // the imminent card is above the one with no date.
      final todayY = tester.getTopLeft(find.text('Today')).dy;
      final undatedY = tester.getTopLeft(find.text(_undatedRow).first).dy;
      expect(todayY, lessThan(undatedY));
    });

    testWidgets('a dated row tomorrow does not pull TODAY onto the dock',
        (tester) async {
      // The mislabel's mechanism in one line: TODAY is drawn by the FIRST row
      // of the today block, and the dock is part of that block.
      await pumpRail(tester, [
        row(1, 'Taco Night',
            lifecycle: 'dated',
            lifecycleNext: isoDay(today.add(const Duration(days: 1)))),
        row(2, 'Band Practice',
            lifecycle: 'tbd', lifecycleParam: 'recurring'),
      ]);

      expect(find.text('TODAY'), findsNothing);
      expect(find.text('Today'), findsNothing);
      expect(find.text('Tomorrow'), findsOneWidget);
      expect(find.text(_undatedRow), findsOneWidget);
    });
  });
}
