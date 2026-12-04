import 'dart:js_interop';

@JS('__mimiEvent')
external JSAny? get _mimiEvent;

/// `window.__mimiEvent` as plain Dart, or null when the page has none.
Map<String, dynamic>? inlineEvent() {
  try {
    final v = _mimiEvent?.dartify();
    if (v is! Map) return null;
    return {for (final e in v.entries) '${e.key}': e.value};
  } catch (_) {
    return null;
  }
}
