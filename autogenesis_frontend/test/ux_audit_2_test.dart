// UX-AUDIT-2 (Sep 18 2026) — the client halves of the follow-through fixes.
//
// Each rule is pinned beside the case it must leave alone, so a fix that
// simply switched something off cannot pass.

import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/renderer/event_context.dart';
import 'package:autogenesis_frontend/widgets/text_invites_panel.dart';

final today = DateTime(2026, 9, 20);

Build past({String role = 'collaborator', Map<String, dynamic>? myRsvp, bool? declined}) => Build.fromJson({
      'id': 7,
      'title': 'Taco night',
      'role': role,
      'lifecycle': 'dated',
      'lifecycle_param': '2026-09-12',
      'lifecycle_next': '2026-09-12',
      if (myRsvp != null) 'my_rsvp': myRsvp,
      if (declined != null) 'declined': declined,
    });

void main() {
  group('H4 – a no is not a night you had', () {
    test('a guest who declined is not on the Memories wall; one who went is', () {
      expect(past(myRsvp: {'status': 'no'}, declined: true).inMemories(today), isFalse);
      expect(past(myRsvp: {'status': 'going'}, declined: false).inMemories(today), isTrue);
    });

    test('a check-in beat the answer: the server says not declined, and that wins', () {
      expect(past(myRsvp: {'status': 'no'}, declined: false).inMemories(today), isTrue);
    });

    test('a single-build refresh (no `declined`) falls back to the answer', () {
      expect(past(myRsvp: {'status': 'no'}).inMemories(today), isFalse);
      expect(past(myRsvp: {'status': 'maybe'}).inMemories(today), isTrue);
    });

    test("the host's own event stays on their wall whatever they answered", () {
      expect(past(role: 'owner', myRsvp: {'status': 'no'}, declined: true).inMemories(today), isTrue);
    });
  });

  group('H5 – answers close for new yeses', () {
    Build withRsvp({bool closed = false, String? deadline}) => Build.fromJson({
          'id': 8,
          'title': 'Picnic',
          'role': 'collaborator',
          'rsvp_closed': closed,
          if (deadline != null) 'rsvp_deadline': deadline,
        });

    test('the host switch closes; the deadline closes the day AFTER', () {
      expect(withRsvp(closed: true).rsvpClosedNow(today), isTrue);
      expect(withRsvp(deadline: '2026-09-20').rsvpClosedNow(today), isFalse);
      expect(withRsvp(deadline: '2026-09-19').rsvpClosedNow(today), isTrue);
      expect(withRsvp().rsvpClosedNow(today), isFalse);
    });
  });

  group("M2 – the time in the viewer's clock", () {
    test('an instant that reads differently here adds "for you"; the same one does not', () {
      // 19:00 on the event's own clock, and an instant whose local reading on
      // THIS machine is whatever it is – so the pair is built from the local
      // reading itself rather than assuming a zone.
      final instant = DateTime.utc(2026, 10, 16, 0, 0);
      final local = instant.toLocal();
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      final day = DateTime(local.year, local.month, local.day);

      // Same wall time here as the host's: unchanged.
      expect(viewerWhen('Thursday · 7 PM CDT', instant.toIso8601String(), '$hh:$mm', day), 'Thursday · 7 PM CDT');

      // A different wall time: the viewer's own is added.
      final other = local.hour == 3 ? '04:00' : '03:00';
      final line = viewerWhen('Thursday · 7 PM CDT', instant.toIso8601String(), other, day);
      expect(line.startsWith('Thursday · 7 PM CDT · '), isTrue);
      expect(line.endsWith(' for you'), isTrue);
    });

    test('a floating time (no instant) is left exactly as the server wrote it', () {
      expect(viewerWhen('Saturday · 7 PM', '', '19:00', null), 'Saturday · 7 PM');
    });
  });

  group('M6 – texting an invitation', () {
    test('the body is percent-encoded, never "+" for a space', () {
      final uri = smsInviteUri('+1 555 010', 'Sam invited you – answer here: https://x.y/a?invite=C');
      expect(uri.startsWith('sms:+1555010?body='), isTrue);
      expect(uri.contains('+'), isTrue, reason: 'the number keeps its +');
      expect(uri.substring(uri.indexOf('body=')).contains('+'), isFalse);
      expect(uri.contains('%20'), isTrue);
    });
  });
}
