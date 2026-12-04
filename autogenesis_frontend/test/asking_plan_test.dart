// ASKING-PLAN (owner, Sep 25 2026): "When Mimi asks" – the days that fit
// this event, each switchable and movable, the words one tap away. It
// replaced "Let Mimi chase" (one approved wording, a model draft, three fixed
// moments), so there is nothing to approve here and no model draft.

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart' show showAskingSheet;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc(Map<String, dynamic>? sheet) : super(socketClient: SocketClient.guest('asking-plan'), buildId: 1) {
    isOwner = true;
    desk = {
      'asking': {'on': true, 'sheet': sheet},
    };
  }

  final calls = <Map<String, dynamic>>[];
  final wordsRows = <String>[];

  @override
  Future<String?> setAsking(Map<String, dynamic> params) async {
    calls.add(params);
    return null;
  }

  Map<String, dynamic> _line(String id, String label, String group, String text) => {
        'id': id,
        'row': 'arc',
        'label': label,
        'text': text,
        'default': text,
        'custom': false,
        'slots': const [],
        'via': 'notify',
        'preview': 'Mimi, for Sam: $text',
        'editable': true,
        'resettable': true,
        'switchable': true,
        'on': true,
        'group': group,
      };

  /// LLM-CALLS-PLAN D: Mimi still writing this event's messages.
  bool writing = false;

  /// The server's `words_voiced` push, as the service takes it.
  void voiced() {
    writing = false;
    wordsVoiced++;
    notifyListeners();
  }

  @override
  Future<List<Map<String, dynamic>>?> wordsForRow(String rowId) async {
    wordsRows.add(rowId);
    wordsWriting = writing;
    return [
      _line('arc.d7', 'A week out', 'To people coming', '📅 Quiz night is a week away'),
      _line('arc.d1', 'The day before', 'To people coming', '⏰ Quiz night is tomorrow'),
      _line('ask.early', 'Early on', "To people who haven't answered", 'Are you coming to Quiz night?'),
      _line('ask.last', 'The last call', "To people who haven't answered", 'Last call for Quiz night.'),
    ];
  }
}

// The toggle itself – the row's label text carries the same words.
Finder _toggle(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label && w.properties.toggled != null);

String _iso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> _rsvpSheet() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return {
    'kind': 'rsvp',
    'start': _iso(today.subtract(const Duration(days: 2))),
    'answer_by': _iso(today.add(const Duration(days: 19))),
    'moments': <Map<String, dynamic>>[
      {'moment': 'early', 'date': _iso(today.add(const Duration(days: 3))), 'on': true, 'placed': false, 'past': false},
      {'moment': 'halfway', 'date': _iso(today.add(const Duration(days: 8))), 'on': true, 'placed': true, 'past': false},
      {'moment': 'last', 'date': _iso(today.add(const Duration(days: 18))), 'on': false, 'placed': false, 'past': false},
    ],
  };
}

Future<void> _open(WidgetTester tester, _Svc svc, {double textScale = 1.0, Size size = const Size(400, 900)}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(child: TextButton(onPressed: () => showAskingSheet(ctx, svc), child: const Text('open'))),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => loadRealFonts());

  testWidgets('the days that fit, each moment named, and the words one tap away', (tester) async {
    final svc = _Svc(_rsvpSheet());
    await _open(tester, svc);

    expect(find.text('When Mimi asks'), findsOneWidget);
    expect(find.text('When'), findsOneWidget);
    expect(find.text('What they get'), findsOneWidget);
    for (final label in ['Early on', 'Halfway', 'The last call']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text("You moved this · Back to Mimi's day and time"), findsOneWidget);
    expect(find.text('Read and change the words'), findsOneWidget);
    expect(find.textContaining('the maybes get the last call too'), findsOneWidget);
    // Nothing to approve, nothing drafted.
    expect(find.text('Turn it on'), findsNothing);
    expect(find.text('Try another'), findsNothing);
  });

  testWidgets('a moment switches off – and back on – with one tap', (tester) async {
    final svc = _Svc(_rsvpSheet());
    await _open(tester, svc);

    await tester.tap(_toggle('Early on'));
    await tester.pumpAndSettle();
    expect(svc.calls.last, {'off': containsAll(['early', 'last'])});

    await tester.tap(_toggle('The last call'));
    await tester.pumpAndSettle();
    expect(svc.calls.last['off'], isEmpty);
  });

  testWidgets('a moved day goes back to the day that fits', (tester) async {
    final svc = _Svc(_rsvpSheet());
    await _open(tester, svc);

    await tester.tap(find.text("You moved this · Back to Mimi's day and time"));
    await tester.pumpAndSettle();
    expect(svc.calls.last, {'moment': 'halfway', 'reset': true});
  });

  testWidgets('a moment the event has no room for says why, and cannot be tapped', (tester) async {
    final sheet = _rsvpSheet();
    (sheet['moments'] as List)[0] = {'moment': 'early', 'date': null, 'on': false, 'placed': false, 'past': false, 'why_not': 'A series asks once a round, the day before.'};
    final svc = _Svc(sheet);
    await _open(tester, svc);

    expect(find.text('A series asks once a round, the day before.'), findsOneWidget);
    await tester.tap(_toggle('Early on'));
    await tester.pumpAndSettle();
    expect(svc.calls, isEmpty);
  });

  testWidgets('while the group picks a day, it says it is asking for the vote', (tester) async {
    final sheet = _rsvpSheet()..['kind'] = 'vote';
    final svc = _Svc(sheet);
    await _open(tester, svc);

    expect(find.text('The last ask'), findsOneWidget);
    expect(find.textContaining("whoever hasn't voted"), findsOneWidget);
  });

  testWidgets('before anybody has the invitation, it says when it starts', (tester) async {
    final svc = _Svc(null);
    await _open(tester, svc);
    expect(find.textContaining('Mimi starts once guests have the invitation'), findsOneWidget);
  });

  // The asks are part of the countdown: their words are the countdown's
  // sheet, one section title per group of people.
  testWidgets("the words open the countdown's sheet, a titled section per group", (tester) async {
    final svc = _Svc(_rsvpSheet());
    await _open(tester, svc);

    await tester.tap(find.text('Read and change the words'));
    await tester.pumpAndSettle();

    expect(svc.wordsRows, ['arc']);
    expect(find.text('The countdown'), findsOneWidget);
    expect(find.text('To people coming'), findsOneWidget);
    expect(find.text("To people who haven't answered"), findsOneWidget);
  });

  // LLM-CALLS-PLAN D (owner, Sep 25 2026): one waiting state over the whole
  // list while Mimi writes the event's messages, not a note per line.
  testWidgets("while Mimi writes the event's messages the whole list waits, then fills in", (tester) async {
    final svc = _Svc(_rsvpSheet())..writing = true;
    await _open(tester, svc);
    await tester.tap(find.text('Read and change the words'));
    // The spinner never settles; step through the sheet's opening instead.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text("Mimi is writing this event's messages"), findsOneWidget);
    expect(find.text('To people coming'), findsNothing);
    expect(find.text('A week out'), findsNothing);

    svc.voiced();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(svc.wordsRows, ['arc', 'arc']);
    expect(find.text("Mimi is writing this event's messages"), findsNothing);
    expect(find.text('To people coming'), findsOneWidget);
  });

  testWidgets('fits a narrow device at the largest text without overflowing', (tester) async {
    final svc = _Svc(_rsvpSheet());
    await _open(tester, svc, textScale: 2.0, size: const Size(360, 1400));
    expect(tester.takeException(), isNull);
    expect(find.text('Halfway'), findsOneWidget);
  });
}
