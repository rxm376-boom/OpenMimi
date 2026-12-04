// Client-side funnel event batching, per AUTH_OBSERVABILITY_PLAN P1.6:
// batch client-side, flush over the ALREADY-OPEN user channel ("track_events"
// handle_in), never one websocket push per screen.
//
// Design rules mirrored from the backend Funnel module:
//   * Best-effort, never load-bearing — every failure is swallowed. Losing an
//     analytics row must never cost a frame, a screen, or a session.
//   * Closed vocabulary — the server drops unknown events; this client doesn't
//     invent names, it emits the ones the backend whitelist already declares.
//   * No fingerprinting — only the validated descriptor + correlation ids
//     (install_id, client_session_id) ride along.
//
// Lifecycle: HomeScreen wires `sender` once the user channel joins and clears
// it on teardown. Events emitted before the channel exists (app_open at
// launch) queue in memory and flush on attach; the queue is capped so a
// never-connecting session can't grow unbounded.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../auth/auth_service.dart';
// os_version is sync (conditional import); device_model is async and cached —
// first events may miss it, the backfill catches every event after.
import '../auth/os_version_stub.dart' if (dart.library.io) '../auth/os_version_io.dart';
import '../config.dart';
import 'device_model.dart';

class FunnelClient {
  FunnelClient._();
  static final FunnelClient instance = FunnelClient._();

  static const _flushEvery = Duration(seconds: 10);
  static const _flushAtCount = 20; // matches the plan; server caps at 25
  static const _maxQueue = 100; // pre-attach backlog cap: drop oldest beyond

  final List<Map<String, dynamic>> _queue = [];
  void Function(List<Map<String, dynamic>> events)? _sender;
  Timer? _timer;
  String? _installId;

  /// Wire the transport (called by HomeScreen once the user channel joins).
  /// Attaching flushes anything queued before the channel existed.
  void attach(void Function(List<Map<String, dynamic>> events) sender) {
    _sender = sender;
    _flush();
  }

  /// Detach on channel teardown (logout / account switch). Queued events wait
  /// for the next attach rather than being lost.
  void detach() {
    _sender = null;
    _timer?.cancel();
    _timer = null;
  }

  /// One-liner for screen views — the instrumentation call every pushed
  /// screen drops into initState. Kept trivially cheap on purpose: a screen
  /// view must never cost a frame.
  void screen(String name) => track('screen_viewed', props: {'screen': name});

  /// Record one event. Fire-and-forget by design; never throws.
  void track(String event, {int? buildId, Map<String, dynamic>? props}) {
    try {
      final e = <String, dynamic>{
        'event': event,
        // The validated descriptor rides on every event so the funnel row can
        // answer "which platform/app version/device was this?" without a join.
        'platform': Config.platformName,
        'app_version': Config.appVersion,
        'os_version': osVersion(),
        'dist_channel': Config.distChannel,
        'client_session_id': AuthService.clientSessionId,
      };
      final model = deviceModelSync();
      if (model != null) e['device_model'] = model;
      if (_installId != null) e['install_id'] = _installId;
      if (buildId != null) e['build_id'] = buildId;
      if (props != null && props.isNotEmpty) e['props'] = props;

      _queue.add(e);
      if (_queue.length > _maxQueue) _queue.removeAt(0);

      if (_installId == null) {
        // Backfill the correlation ids once, then let them ride future events.
        unawaited(AuthService().installId().then((id) => _installId = id).catchError((_) => ''));
      }
      if (model == null) {
        unawaited(deviceModel().catchError((_) => 'unknown'));
      }

      if (_queue.length >= _flushAtCount) {
        _flush();
      } else if (_sender != null) {
        // NO SENDER, NO TIMER: a flush with nothing attached does nothing,
        // and `attach` flushes the queue itself. An armed timer here was only
        // ever a pending timer in every widget test that tracked something
        // after its body had detached.
        _timer ??= Timer(_flushEvery, _flush);
      }
    } catch (_) {
      // Analytics must never break the app.
    }
  }

  /// Flush immediately (used on app-background, when the OS may kill us).
  void flushNow() => _flush();

  void _flush() {
    _timer?.cancel();
    _timer = null;
    final send = _sender;
    if (send == null || _queue.isEmpty) return;
    final all = List<Map<String, dynamic>>.from(_queue);
    _queue.clear();
    try {
      // The server caps a track_events batch at 25 — a launch backlog flushed
      // at attach must be chunked or everything past the cap silently drops.
      for (var i = 0; i < all.length; i += _flushAtCount) {
        final end = (i + _flushAtCount < all.length) ? i + _flushAtCount : all.length;
        send(all.sublist(i, end));
      }
    } catch (_) {
      // Dropped batch — analytics is best-effort.
    }
  }
}

/// Zero-layout wrapper that reports one screen_viewed when it mounts — the
/// instrumentation path for STATELESS surfaces (adding a whole State just to
/// get initState would be worse than this widget). Stateful screens call
/// FunnelClient.instance.screen() in initState directly.
class ScreenViewTracker extends StatefulWidget {
  final String name;
  final Widget child;

  const ScreenViewTracker({super.key, required this.name, required this.child});

  @override
  State<ScreenViewTracker> createState() => _ScreenViewTrackerState();
}

class _ScreenViewTrackerState extends State<ScreenViewTracker> {
  @override
  void initState() {
    super.initState();
    FunnelClient.instance.screen(widget.name);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
