import 'dart:ui' show PlatformDispatcher;

import 'device_zone_stub.dart' if (dart.library.js_interop) 'device_zone_web.dart' as platform;

/// CAPABILITY LAYER (Phase 2): the live device locale (BCP-47) + IANA timezone,
/// sent in the join payload so the server can resolve the caller's own display
/// facets (currency, units, date/time, local clock). Best-effort: the timezone
/// is returned ONLY when it looks IANA ("Region/City") — a bare abbreviation
/// ("EST") is dropped so the server seeds from the session country instead.
class DeviceLocale {
  static String? bcp47() {
    try {
      final tag = PlatformDispatcher.instance.locale.toLanguageTag();
      return tag.isEmpty ? null : tag;
    } catch (_) {
      return null;
    }
  }

  static String? ianaTimezone() {
    // WALK 2026-10-09 F13: the browser names its zone through Intl; Dart's
    // own reading there is "Central Daylight Time", which is dropped below,
    // so every online event made on the web was saved with floating times.
    final browser = platform.platformTimeZone();
    if (browser != null && browser.contains('/')) return browser;
    try {
      final tz = DateTime.now().timeZoneName;
      return tz.contains('/') ? tz : null;
    } catch (_) {
      return null;
    }
  }

  /// The device's live UTC offset in minutes (e.g. -300 for Chicago in
  /// summer). Sent alongside the IANA name because the server has no tz
  /// database: the offset is what lets caller-local "today" (date windows,
  /// streaks, $today) work server-side. Live per connect, so DST is free.
  static int tzOffsetMinutes() {
    try {
      return DateTime.now().timeZoneOffset.inMinutes;
    } catch (_) {
      return 0;
    }
  }

  /// The `{locale, timezone, tz_offset}` fields to fold into a join payload /
  /// user_context.
  static Map<String, dynamic> joinFields() {
    final out = <String, dynamic>{};
    final l = bcp47();
    if (l != null) out['locale'] = l;
    final tz = ianaTimezone();
    if (tz != null) out['timezone'] = tz;
    out['tz_offset'] = tzOffsetMinutes();
    return out;
  }
}
