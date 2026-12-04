import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

@JS('__mimiEvent')
external JSAny? get _mimiEvent;

/// web/index.html listens for this and fades its loading screen out.
void announcePageReady() {
  try {
    web.window.dispatchEvent(web.Event('mimi-page-ready'));
  } catch (_) {}
}

/// Milliseconds from the start of the navigation to now – the visit's whole
/// wait, downloads included.
int? msSinceNavigation() {
  try {
    return web.window.performance.now().round();
  } catch (_) {
    return null;
  }
}

bool hadEventHead() {
  try {
    return _mimiEvent != null;
  } catch (_) {
    return false;
  }
}

/// True when the app's main script came from the browser's cache – a returning
/// visitor – read from the resource timing the browser already keeps.
bool likelyRepeatVisit() {
  try {
    final entries = web.window.performance.getEntriesByType('resource').toDart;
    for (final e in entries) {
      if (!e.name.contains('main.dart.js')) continue;
      final size = e.getProperty<JSNumber?>('transferSize'.toJS)?.toDartDouble;
      return size != null && size == 0;
    }
  } catch (_) {}
  return false;
}
