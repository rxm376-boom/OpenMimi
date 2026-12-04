// UX-AUDIT-4 M3, on the device: a guest taps Going, Maybe or Can't make it in
// the invitation (or the chase) email, and the event opens with that answer
// PICKED on the RSVP card – never sent. A mail scanner follows every link in
// an email, so arriving answers nothing; the guest's one tap does. Real fonts,
// at the smallest device width and iOS's largest text (3.1x), because the
// card the pick opens is new and must hold there.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/email_answer.dart';

import 'support/real_fonts.dart';

typedef _Sent = List<(String, Map<String, dynamic>)>;

final _where = <String>[];

void _holds(WidgetTester tester) {
  final ex = tester.takeException();
  expect(ex, isNull, reason: 'at ${_where.join(', ')}');
}

Future<_Sent> _pump(
  WidgetTester tester,
  Map<String, dynamic> state, {
  Size size = const Size(320, 1600),
  double scale = 3.1,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  _where.clear();
  final orig = FlutterError.onError;
  FlutterError.onError = (details) {
    final m = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(details.toString());
    _where.add(m?.group(0) ?? '${details.exception}');
    orig?.call(details);
  };
  addTearDown(() => FlutterError.onError = orig);
  await tester.pumpWidget(_app(state, sent, scale));
  // The card reports the pick after its first frame.
  await tester.pump();
  return sent;
}

Widget _app(Map<String, dynamic> state, _Sent sent, double scale) => MaterialApp(
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'Rsvp', 'title': 'Coming?'},
                ],
              },
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) =>
                sent.add((id, payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{})),
          ),
        ),
      ),
    );

Map<String, dynamic> _rsvp({String? status, bool loaded = true}) => {
      'open': true,
      'counts': loaded ? {'going': 3, 'maybe': 1, 'no': 0, 'headcount': 3} : const <String, dynamic>{},
      'going': const [],
      'maybe': const [],
      'no': const [],
      'mine': status == null ? null : {'status': status, 'plus_ones': 0, 'note': ''},
      // A host question rides the Going step: "Which days?" on a weekend.
      'days': {
        'asked': true,
        'label': 'Which days?',
        'days': [
          {'n': 1, 'date': '2026-10-02', 'label': 'Fri 2', 'going': 3, 'headcount': 3},
          {'n': 2, 'date': '2026-10-03', 'label': 'Sat 3', 'going': 3, 'headcount': 3},
        ],
        'line': '',
        'mine': null,
        'people': const [],
      },
    };

Map<String, dynamic> _state(String? answer, {String? status, bool host = false, bool loaded = true}) => {
      r'$rsvp': _rsvp(status: status, loaded: loaded),
      r'$email_answer': answer,
      r'$context': {'owner_name': 'Sam', if (host) 'is_host': true, if (host) 'is_owner': true},
    };

List<Map<String, dynamic>> _of(_Sent sent, String id) => [for (final s in sent) if (s.$1 == id) s.$2];

void main() {
  setUpAll(loadRealFonts);

  group('the link', () {
    test('reads the answer from the path query or from inside the fragment', () {
      expect(EmailAnswer.parse(Uri.parse('https://mimi.example/sam/30th?invite=AB12&answer=going')), 'going');
      expect(EmailAnswer.parse(Uri.parse('https://mimi.example/#/e/tok?invite=AB12&answer=no')), 'no');
      expect(EmailAnswer.parse(Uri.parse('https://mimi.example/sam/30th?invite=AB12&answer=MAYBE')), 'maybe');
      expect(EmailAnswer.parse(Uri.parse('https://mimi.example/sam/30th?invite=AB12&answer=yes')), isNull);
      expect(EmailAnswer.parse(Uri.parse('https://mimi.example/sam/30th?invite=AB12')), isNull);
    });

    test('is spent once an answer is sent, and never offered again', () {
      EmailAnswer.offer('maybe');
      expect(EmailAnswer.pending, 'maybe');
      EmailAnswer.sent('maybe');
      expect(EmailAnswer.pending, isNull);
      EmailAnswer.offer('no');
      EmailAnswer.dismiss();
      expect(EmailAnswer.pending, isNull);
    });
  });

  group('the RSVP card, opened from an email button', () {
    testWidgets('Going opens the Going step with the host\'s question – nothing is sent until "I\'m in"', (tester) async {
      final sent = await _pump(tester, _state('going'));
      _holds(tester);

      expect(find.text("I'm in"), findsOneWidget);
      expect(find.text('Which days?'), findsOneWidget);
      expect(_of(sent, '__rsvp_set__'), isEmpty, reason: 'arriving must never answer');
      expect(_of(sent, '__email_answer__').single, {'event': 'shown', 'answer': 'going'});

      await tester.ensureVisible(find.text("I'm in"));
      await tester.tap(find.text("I'm in"));
      await tester.pump();
      await tester.pump();

      expect(_of(sent, '__rsvp_set__').single['status'], 'going');
      expect(_of(sent, '__rsvp_set__').single['days'], [1, 2]);
      expect(_of(sent, '__email_answer__').last, {'event': 'sent', 'answer': 'going'});
      _holds(tester);
    });

    testWidgets("Can't make it asks nothing and sends on one tap", (tester) async {
      final sent = await _pump(tester, _state('no'));
      _holds(tester);

      expect(find.text("Sorry you'll miss it – we'll let Sam know."), findsOneWidget);
      expect(find.text('Which days?'), findsNothing);
      expect(_of(sent, '__rsvp_set__'), isEmpty, reason: 'arriving must never answer');

      await tester.ensureVisible(find.text("Can't make it"));
      await tester.tap(find.text("Can't make it"));
      await tester.pump();
      await tester.pump();

      expect(_of(sent, '__rsvp_set__'), hasLength(1));
      expect(_of(sent, '__rsvp_set__').single['status'], 'no');
      expect(_of(sent, '__email_answer__').last, {'event': 'sent', 'answer': 'no'});
      expect(find.textContaining("Sorry you'll miss it"), findsNothing);
      _holds(tester);
    });

    testWidgets('Maybe waits on its tap, and "Not now" puts it away without answering', (tester) async {
      final sent = await _pump(tester, _state('maybe'));
      _holds(tester);

      expect(find.text("Not sure yet? We'll let Sam know you might come."), findsOneWidget);
      await tester.ensureVisible(find.text('Not now'));
      await tester.tap(find.text('Not now'));
      await tester.pump();
      await tester.pump();

      expect(_of(sent, '__rsvp_set__'), isEmpty);
      expect(_of(sent, '__email_answer__').last, {'event': 'dismissed', 'answer': 'maybe'});
      expect(find.textContaining('Not sure yet?'), findsNothing);
      _holds(tester);
    });

    testWidgets('another answer from the row takes the pick\'s place', (tester) async {
      final sent = await _pump(tester, _state('no'));
      await tester.ensureVisible(find.text('Maybe'));
      await tester.tap(find.text('Maybe'));
      await tester.pump();
      await tester.pump();

      expect(_of(sent, '__rsvp_set__').single['status'], 'maybe');
      expect(_of(sent, '__email_answer__').last, {'event': 'sent', 'answer': 'maybe'});
    });

    testWidgets('waits for the answer the server holds before picking anything', (tester) async {
      final sent = <(String, Map<String, dynamic>)>[];
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 1600);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_app(_state('no', loaded: false), sent, 1.0));
      await tester.pump();
      expect(find.textContaining("Sorry you'll miss it"), findsNothing);
      expect(_of(sent, '__email_answer__'), isEmpty);

      // The payload lands: they had already said no, so there is nothing to pick.
      await tester.pumpWidget(_app(_state('no', status: 'no'), sent, 1.0));
      await tester.pump();
      expect(find.textContaining("Sorry you'll miss it"), findsNothing);
      expect(_of(sent, '__email_answer__').single, {'event': 'dismissed', 'answer': 'no'});
      expect(_of(sent, '__rsvp_set__'), isEmpty);
    });

    testWidgets('a host opening a guest\'s link picks nothing', (tester) async {
      final sent = await _pump(tester, _state('going', host: true));
      expect(find.text("I'm in"), findsNothing);
      expect(_of(sent, '__email_answer__').single['event'], 'dismissed');
      expect(_of(sent, '__rsvp_set__'), isEmpty);
    });

    testWidgets('no answer on the link, no pick', (tester) async {
      final sent = await _pump(tester, _state(null));
      expect(find.text("I'm in"), findsNothing);
      expect(find.textContaining("Sorry you'll miss it"), findsNothing);
      expect(_of(sent, '__email_answer__'), isEmpty);
    });
  });
}
