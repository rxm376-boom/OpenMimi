// lib/widgets/app_open_tracker.dart
//
// Device-local "when did I last open this app" memory, backing the launcher
// tiles' quiet "opened 2d ago" caption. Deliberately client-side (a
// SharedPreferences map) — it's a soft, per-device recency hint, not shared
// state, so it needs no server round-trip and no schema.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../services/funnel_client.dart';

class AppOpenTracker {
  static const _prefsKey = 'app_last_opened_ms';

  static Map<String, int> _map = {};
  static bool _loaded = false;
  static Future<void>? _loading;

  /// Load the map once; safe to call repeatedly / concurrently.
  static Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  static Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _map = decoded.map(
            (k, v) => MapEntry(k.toString(), (v as num).toInt()),
          );
        }
      }
    } catch (_) {
      // A corrupt prefs blob just means no captions until re-recorded.
    }
    _loaded = true;
  }

  /// Stamp "now" for a build. Fire-and-forget from app-open sites. Also the
  /// single choke point every build-open flows through, so the durable
  /// build_opened funnel event is emitted here rather than at N call sites.
  static Future<void> record(int buildId) async {
    FunnelClient.instance.track('build_opened', buildId: buildId);
    await ensureLoaded();
    _map['$buildId'] = DateTime.now().millisecondsSinceEpoch;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_map));
    } catch (_) {}
  }

  static DateTime? lastOpened(int buildId) {
    final ms = _map['$buildId'];
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// A quiet caption ("opened 5m ago"), or null when never opened here.
  static String? label(int buildId) {
    final t = lastOpened(buildId);
    if (t == null) return null;
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'opened just now';
    if (d.inMinutes < 60) return 'opened ${d.inMinutes}m ago';
    if (d.inHours < 24) return 'opened ${d.inHours}h ago';
    if (d.inDays < 30) return 'opened ${d.inDays}d ago';
    final months = d.inDays ~/ 30;
    return 'opened ${months}mo ago';
  }
}
