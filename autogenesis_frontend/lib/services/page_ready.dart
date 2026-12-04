// EVENT-PAGE-PLAN §1 – TELLING THE PAGE THE APP HAS ARRIVED.
//
// web/index.html keeps its loading screen – the event's own, on an event
// address – up until the app has something to show. Flutter's own signal
// (`flutter-first-frame`) fires on the app's FIRST frame, which is the app's
// loading screen (signing in, finding the event, joining it), so fading on it
// swapped the event's name for a spinner for several seconds.
//
// So the signal is ours: the first frame drawn with NO [MimiLoading] on
// screen. Every wait on the way into an event is a MimiLoading, and every
// place the way can end – the event, "can't connect", "event not found", the
// sign-in screen, the home – is not, so nothing has to remember to call this.
// It fires once, then stops watching. It also records how long the visit took
// to reach that screen (`page_ready`), which is the number EVENT-PAGE-PLAN
// §1b is measured by.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/scheduler.dart';

import '../widgets/mimi_loading.dart';
import 'funnel_client.dart';
import 'inline_event.dart';
import 'page_ready_stub.dart'
    if (dart.library.js_interop) 'page_ready_web.dart' as platform;

class PageReady {
  PageReady._();

  static bool _watching = false;
  static bool _done = false;

  /// Start watching frames. Call once, after runApp. A no-op off the web.
  static void watch() {
    if (!kIsWeb || _watching) return;
    _watching = true;
    SchedulerBinding.instance.addPersistentFrameCallback((_) {
      if (_done || MimiLoading.showing.value > 0) return;
      _done = true;
      // After THIS frame is on screen, not while it is being built.
      SchedulerBinding.instance.addPostFrameCallback((_) => _announce());
    });
  }

  static void _announce() {
    platform.announcePageReady();
    final ms = platform.msSinceNavigation();
    FunnelClient.instance.track('page_ready', props: {
      'ms': ?ms,
      // Did the page arrive with the event's own head (and so its own
      // loading screen)? The comparison EVENT-PAGE-PLAN §1b asks for.
      'event_head': platform.hadEventHead(),
      'repeat': platform.likelyRepeatVisit(),
    });
  }

  /// Test seam.
  static void resetForTest() {
    _watching = false;
    _done = false;
    InlineEvent.resetForTest();
  }
}
