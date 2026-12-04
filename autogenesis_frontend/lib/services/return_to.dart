// lib/services/return_to.dart
//
// UX-AUDIT M8 — SIGNING IN FROM A GUEST PAGE LANDS BACK ON THE EVENT.
//
// A guest taps "Add a photo", is told "Sign in to join in – you'll come back
// to this event", and signs in. Three ways that promise broke:
//
//   * the emailed sign-in link opens a NEW tab at /#/auth/callback, which
//     knows nothing about the event, and lands on home;
//   * on a device the tapped event link is consumed once, so the next sign-in
//     rebuild of the app's root dropped the guest page for the landing;
//   * an event the guest had not answered yet is not on their home at all.
//
// So the event a signed-out guest has open is remembered here — with the code
// that is theirs on it, when they have one, so their answers become their
// account's — and the first signed-in build opens it. Stored in
// SharedPreferences, which on the web is localStorage and therefore visible
// to the tab the email link opens. Half an hour: long enough to find the
// email, short enough that signing in tomorrow does not throw somebody onto
// yesterday's event.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A draft link can cross tabs when email sign-in completes. Only the
/// first-party review location is retained, without credentials or hostnames.
class AgentReviewReturn {
  static const _key = 'agent_review_return';

  static Uri? location(String id, Map<String, String> query) {
    final revision = int.tryParse(query['revision'] ?? '');
    if (!RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id) || revision == null || revision < 1) return null;
    return Uri(path: '/agent/drafts/$id/preview', queryParameters: {
      'revision': '$revision',
      if (['internal', 'external'].contains(query['surface'])) 'surface': query['surface']!,
      if (['host', 'new', 'going'].contains(query['mode'])) 'mode': query['mode']!,
    });
  }

  static Future<void> remember(Uri review) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode({'path': review.toString(), 'at': DateTime.now().millisecondsSinceEpoch}));
    } catch (_) {}
  }

  static Future<String?> take({DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      await prefs.remove(_key);
      final data = jsonDecode(raw);
      final path = Uri.parse(data['path']);
      final age = (now ?? DateTime.now()).millisecondsSinceEpoch - (data['at'] as int);
      final segments = path.pathSegments;
      if (age < 0 || age > ReturnTo.ttl.inMilliseconds || path.hasScheme || path.hasAuthority ||
          segments.length != 4 || segments[0] != 'agent' || segments[1] != 'drafts' || segments[3] != 'preview') return null;
      return location(segments[2], path.queryParameters)?.toString();
    } catch (_) {
      return null;
    }
  }
}

class ReturnToEvent {
  final int? buildId;
  final String? shareToken;
  final String? code;

  const ReturnToEvent({this.buildId, this.shareToken, this.code});
}

class ReturnTo {
  static const _key = 'return_to_event';
  static const ttl = Duration(minutes: 30);

  /// Remember the event a signed-out guest has open. Called whenever the guest
  /// screen holds a working page, and again when the guest gets a code.
  static Future<void> remember({int? buildId, String? shareToken, String? code}) async {
    if (buildId == null && (shareToken == null || shareToken.isEmpty)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          if (buildId != null) 'build_id': buildId,
          if (shareToken != null && shareToken.isNotEmpty) 'token': shareToken,
          if (code != null && code.isNotEmpty) 'code': code,
          'at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {
      // A place we could not write to is a sign-in that lands on home, as it
      // always did — never a failure the guest sees.
    }
  }

  /// The remembered event, once: reading clears it. Null when there is none,
  /// or it is older than [ttl].
  static Future<ReturnToEvent?> take({DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      await prefs.remove(_key);
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final at = DateTime.tryParse('${m['at'] ?? ''}');
      if (at == null || (now ?? DateTime.now()).toUtc().difference(at) > ttl) return null;
      final id = m['build_id'];
      final token = m['token']?.toString();
      if (id is! int && (token == null || token.isEmpty)) return null;
      return ReturnToEvent(
        buildId: id is int ? id : null,
        shareToken: token,
        code: m['code']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// UX-AUDIT-2 L1 — "MAKE YOUR OWN" MEANS MAKE ONE.
///
/// A guest tapping "Make your own event" signed in and landed back on the
/// HOST's event: the event's address was still in the address bar (web), the
/// tapped link was still stashed (native), and [ReturnTo] remembered it too.
/// So the door sets this intent on the way in, and the signed-in startup reads
/// it AHEAD of every deep link: it opens create, and the event it came from
/// is not reopened.
///
/// Held in memory for a sign-in that completes in this process (native, and
/// the web tab that stays), and on the device for one that does not (the
/// emailed link opening a new tab).
class CreateIntent {
  static const _key = 'create_intent';
  static const ttl = Duration(minutes: 30);

  static bool _pending = false;

  /// Is an intent pending in THIS process? Synchronous, for the first build.
  static bool get pendingNow => _pending;

  static Future<void> set() async {
    _pending = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, DateTime.now().toUtc().toIso8601String());
    } catch (_) {}
  }

  /// The intent, once: reading clears it. False when there is none or it is
  /// older than [ttl].
  static Future<bool> take({DateTime? now}) async {
    final inProcess = _pending;
    _pending = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) await prefs.remove(_key);
      if (inProcess) return true;
      final at = raw == null ? null : DateTime.tryParse(raw);
      return at != null && (now ?? DateTime.now()).toUtc().difference(at) <= ttl;
    } catch (_) {
      return inProcess;
    }
  }

  /// Forget it (the guest backed out of sign-in).
  static Future<void> clear() async {
    _pending = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {}
  }
}

/// CREATE-PLAN §16 — THE SENTENCE TYPED BEFORE SIGNING IN.
///
/// Somebody who has not signed in yet describes what they are planning on the
/// signed-out create sheet and taps Build. That tap is the decision to make the
/// event, so it must not be asked for twice: the sentence (and the When chip,
/// if they tapped one) is kept here, [CreateIntent] routes the first signed-in
/// build to home, and home builds it straight away instead of opening create.
///
/// Same storage and the same half hour as [CreateIntent], for the same reason:
/// the emailed sign-in link opens a NEW tab, which must still find it. Reading
/// clears it — a draft builds once. Nothing leaves the device before sign-in.
class CreateDraft {
  final String prompt;
  final Map<String, dynamic>? timeShape;

  final bool blank;

  const CreateDraft(this.prompt, {this.timeShape, this.blank = false});

  static const _key = 'create_draft';
  static const ttl = CreateIntent.ttl;

  static Future<void> save(String prompt, {Map<String, dynamic>? timeShape, bool blank = false}) async {
    final text = prompt.trim();
    if (text.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'prompt': text,
          if (blank) 'blank': true,
          if (timeShape != null) 'time_shape': timeShape,
          'at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  /// The draft, once: reading clears it. Null when there is none, it is older
  /// than [ttl], or it does not parse.
  static Future<CreateDraft?> take({DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      await prefs.remove(_key);
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final at = DateTime.tryParse('${m['at'] ?? ''}');
      if (at == null || (now ?? DateTime.now()).toUtc().difference(at) > ttl) return null;
      final prompt = '${m['prompt'] ?? ''}'.trim();
      if (prompt.isEmpty) return null;
      final shape = m['time_shape'];
      return CreateDraft(
        prompt,
        blank: m['blank'] == true,
        timeShape: shape is Map ? Map<String, dynamic>.from(shape) : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Forget it (they backed out of sign-in).
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {}
  }
}

/// WALK 2026-10-09 F01 — THE WORDS WRITTEN BEFORE SIGNING IN.
///
/// A guest without an account writes in the guestbook and taps Sign; a
/// guestbook entry takes an account (owner, Sep 25 2026), so the sign-in
/// opens – and the event they come back to is a new screen, signed in, with
/// an empty box. The note to the studio had to be typed again.
///
/// The tap on Sign was the decision, so it is not asked for twice: the words
/// are kept here, and the first time this account opens the same event they
/// are signed (MiniappScreen). Same storage and the same half hour as
/// [ReturnTo], for the same reason – the emailed sign-in link opens a new tab.
/// Backing out of the sign-in forgets them. Nothing leaves the device before.
///
/// A REVIEW TOO (walk Oct 10 2026, F20): five stars and a line for the
/// kitchen came back as an empty review box after the sign-up. A draft with
/// [stars] above zero is a review and goes up as one.
class GuestbookDraft {
  final int buildId;
  final String collection;
  final String text;

  /// 1–5 for a review; 0 for guestbook words.
  final int stars;

  const GuestbookDraft(this.buildId, this.collection, this.text, {this.stars = 0});

  bool get isReview => stars > 0;

  static const _key = 'guestbook_draft';
  static const ttl = ReturnTo.ttl;

  static Future<void> save({required int buildId, required String collection, required String text, int stars = 0}) async {
    final words = text.trim();
    if (words.isEmpty || collection.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'build_id': buildId,
          'collection': collection,
          'text': words,
          if (stars > 0) 'stars': stars,
          'at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  /// This event's draft, once: reading clears it. Null when there is none for
  /// [buildId], it is older than [ttl], or it does not parse. A draft for
  /// another event is left where it is.
  static Future<GuestbookDraft?> take(int buildId, {DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      if (m is! Map || m['build_id'] != buildId) return null;
      await prefs.remove(_key);
      final at = DateTime.tryParse('${m['at'] ?? ''}');
      if (at == null || (now ?? DateTime.now()).toUtc().difference(at) > ttl) return null;
      final collection = '${m['collection'] ?? ''}';
      final text = '${m['text'] ?? ''}'.trim();
      if (collection.isEmpty || text.isEmpty) return null;
      final stars = m['stars'] is int ? (m['stars'] as int).clamp(0, 5) : 0;
      return GuestbookDraft(buildId, collection, text, stars: stars);
    } catch (_) {
      return null;
    }
  }

  /// Forget it (they backed out of the sign-in).
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {}
  }
}
