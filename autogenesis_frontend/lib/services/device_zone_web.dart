import 'dart:js_interop';

// WALK 2026-10-09 F13 – the browser's own IANA zone. Dart on the web names the
// zone from the browser's date string ("Central Daylight Time"), which no
// calendar or server can use, so an online event made in a browser was saved
// with floating times. `Intl` knows the real name.

@JS('Intl.DateTimeFormat')
extension type _DateTimeFormat._(JSObject _) implements JSObject {
  external factory _DateTimeFormat();
  external _ResolvedOptions resolvedOptions();
}

extension type _ResolvedOptions._(JSObject _) implements JSObject {
  external String? get timeZone;
}

/// "America/Chicago", or null when the browser does not say.
String? platformTimeZone() {
  try {
    final zone = _DateTimeFormat().resolvedOptions().timeZone;
    return zone == null || zone.isEmpty ? null : zone;
  } catch (_) {
    return null;
  }
}
