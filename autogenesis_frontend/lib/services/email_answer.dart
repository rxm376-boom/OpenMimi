// UX-AUDIT-4 M3 – ANSWERING FROM THE EMAIL.
//
// The invitation and the chase email carry three buttons: Going · Maybe ·
// Can't make it. Each is the guest's own link with the answer on it
// (`…?invite=<code>&answer=going|maybe|no`, or the same query inside the
// `/#/e/…` fragment). The event opens with that answer PICKED and nothing
// saved: mail scanners follow every link in an email, so a link that answered
// by being opened would say "Going" for everyone. The guest's tap on the RSVP
// is the answer.
//
// Read from the address once, held until the guest sends an answer (any
// answer) or puts the pick away, so a rebuilt or re-mounted RSVP card does
// not lose it and a sent one never comes back.

import 'funnel_client.dart';

class EmailAnswer {
  EmailAnswer._();

  /// The answers an email button may carry – the RSVP's own three.
  static const answers = {'going', 'maybe', 'no'};

  static String? _pending;
  static bool _read = false;
  static bool _openedTracked = false;
  static String? _offered;

  /// The `answer` on a link, from either URL strategy: the query on the path
  /// (`/sam/30th?invite=X&answer=going`) or the query inside the hash
  /// fragment (`/#/e/42?invite=X&answer=going`). Null for anything else.
  static String? parse(Uri uri) {
    String? pick(Map<String, String> q) {
      final a = (q['answer'] ?? '').trim().toLowerCase();
      return answers.contains(a) ? a : null;
    }

    final direct = pick(uri.queryParameters);
    if (direct != null) return direct;
    final frag = uri.fragment;
    if (frag.isEmpty) return null;
    try {
      return pick(Uri.parse(frag.startsWith('/') ? frag : '/$frag').queryParameters);
    } catch (_) {
      return null;
    }
  }

  /// The answer this visit arrived with and has not yet sent, or null.
  static String? get pending {
    if (!_read) {
      _read = true;
      try {
        _pending = parse(Uri.base);
      } catch (_) {
        _pending = null;
      }
      _offered = _pending;
    }
    return _pending;
  }

  /// Seed the pick directly – a native link, or a test.
  static void offer(String? answer) {
    _read = true;
    _pending = answers.contains(answer) ? answer : null;
    _offered = _pending;
    _openedTracked = false;
  }

  /// The RSVP showed the pick: count the click-through once per visit.
  static void shown() {
    final a = _pending;
    if (a == null || _openedTracked) return;
    _openedTracked = true;
    FunnelClient.instance.track('email_answer_opened', props: {'answer': a});
  }

  /// The guest sent an answer while the pick stood: count it, and stand the
  /// pick down so it is never offered again.
  static void sent(String answer) {
    final offered = _offered;
    if (_pending == null || offered == null) return;
    _pending = null;
    FunnelClient.instance.track('email_answer_confirmed', props: {
      'offered': offered,
      'answer': answer,
      'changed': answer != offered,
    });
  }

  /// The guest put the pick away without sending anything.
  static void dismiss() => _pending = null;
}

// UX-AUDIT-5 H2 – A GOING THAT NEEDS THE STEP.
//
// A first Going from the home screen or an invitation, on an event whose
// Going step asks something (the host's questions, needs, how they're
// getting there, names, days), is refused by the server with `open_step`,
// and the app opens the event with Going PICKED on the RSVP card – the same
// pick an email's button leaves, so the card, not a second form, finishes
// the answer. Keyed by event: a member may open several, and a pick meant
// for one must never appear on another.
class StepAnswer {
  StepAnswer._();

  static final Map<int, String> _pending = {};

  /// Pick [answer] on [buildId]'s RSVP the next time it is drawn.
  static void offer(int buildId, String answer) {
    if (EmailAnswer.answers.contains(answer)) _pending[buildId] = answer;
  }

  /// The pick waiting on this event, or null.
  static String? pendingFor(int? buildId) => buildId == null ? null : _pending[buildId];

  /// The card sent an answer or put the pick away.
  static void clear(int? buildId) {
    if (buildId != null) _pending.remove(buildId);
  }
}
