import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:url_launcher/url_launcher.dart';

/// Opens an external link for the `open_url` action — used by news/article
/// feeds to reach the source story.
///
/// UX: launches in an IN-APP browser (SFSafariViewController on iOS, Chrome
/// Custom Tabs on Android, a new tab on web), so the reader can swipe back and
/// stay in the app.
///
/// SECURITY: these URLs come from RSS feeds, web scrapes and LLM output — not
/// our code — so we only ever launch `http`/`https`. Anything else
/// (`javascript:`, `file:`, custom app deep-link schemes, …) is refused, so a
/// poisoned feed can't get the app to launch a hostile scheme.
///
/// Returns `true` on success, `false` if the URL is missing, not http(s), or
/// the platform refused to launch it (so the caller can show a toast).
Future<bool> openExternalUrl(String raw) async {
  var trimmed = raw.trim();
  if (trimmed.isEmpty) return false;

  // Owners paste bare domains ("venmo.com/u/handle", "www.site.com") with NO
  // scheme; Uri then has an empty scheme and the launch is refused ("couldn't
  // open link"). Assume https:// when there's no scheme. This is safe: a genuine
  // non-http scheme (javascript:, file:, data:) has no "://" either, so it also
  // gets https:// prepended — turning it into a harmless, unlaunchable https URL
  // rather than a dangerous scheme — and the http/https guard below is the real
  // gate regardless.
  if (!trimmed.contains('://')) {
    trimmed = 'https://$trimmed';
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;

  try {
    // inAppBrowserView is a NATIVE capability (SFSafariViewController / Chrome
    // Custom Tabs). On web it's unsupported and throws, so fall back to the
    // platform default, which opens a new browser tab.
    final mode =
        kIsWeb ? LaunchMode.platformDefault : LaunchMode.inAppBrowserView;
    return await launchUrl(uri, mode: mode);
  } catch (_) {
    return false;
  }
}
