// EVENT-PAGE-PLAN §1 – THE EVENT THE PAGE ALREADY KNOWS.
//
// On an event address the edge stitches the event's head into index.html
// (nginx SSI → ShareController.head/2), and that head leaves
// `window.__mimiEvent` on the page: `resolved` is exactly what the app's own
// resolve call would have answered for this address. Reading it here saves
// the one round trip between the app starting and the event being joined.
//
// ONE-SHOT and ADDRESS-BOUND: it answers only for the address the page was
// served at, and only the first time, so a later lookup (a signed-in shell
// opening some other event) always asks the server.

import 'inline_event_stub.dart'
    if (dart.library.js_interop) 'inline_event_web.dart' as platform;

class InlineEvent {
  InlineEvent._();

  static bool _taken = false;

  /// The page's own resolved address for [slug] or [handle]/[path] or
  /// [token] – `{build_id, url, share_token?, moved?}` – or null when the
  /// page carried none, it is for a different address, or it was used.
  static Map<String, dynamic>? takeResolved({
    String? slug,
    String? handle,
    String? path,
    String? token,
  }) {
    if (_taken) return null;
    final raw = platform.inlineEvent();
    if (raw == null) return null;
    final resolved = raw['resolved'];
    if (resolved is! Map || resolved['build_id'] is! num) return null;
    if (!_isThisPage(slug: slug, handle: handle, path: path, token: token)) return null;
    _taken = true;
    return {
      for (final e in resolved.entries) '${e.key}': e.value,
      'build_id': (resolved['build_id'] as num).toInt(),
    };
  }

  static bool _isThisPage({String? slug, String? handle, String? path, String? token}) {
    final base = Uri.base;
    final segs = base.pathSegments.where((s) => s.isNotEmpty).toList();
    String low(String? s) => (s ?? '').trim().toLowerCase();
    if (slug != null) {
      final label = base.host.split('.').first;
      return low(label) == low(slug);
    }
    if (token != null) {
      return segs.length == 2 && segs[0] == 'e' && segs[1] == token;
    }
    if (handle != null && path != null) {
      return segs.length == 2 && low(segs[0]) == low(handle) && low(segs[1]) == low(path);
    }
    return false;
  }

  /// Test seam: forget that the inline answer was used.
  static void resetForTest() => _taken = false;
}
