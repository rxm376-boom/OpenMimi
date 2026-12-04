import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'firebase_boot.dart';
import 'user_channel_service.dart';

/// Where this device stands on notifications.
enum PushAsk {
  /// Never asked – the system prompt is still unspent.
  ask,

  /// Allowed (or provisionally, on iOS).
  allowed,

  /// Said no at the system prompt. Only the device's settings can undo it,
  /// so the app never asks again.
  blocked,

  /// No push on this platform, or Firebase is not available.
  unavailable,
}

/// Owns the device's push lifecycle: learn where permission stands, ask when
/// the person has said yes on our own screen (push_primer_sheet.dart), fetch
/// the FCM token, hand it to the server (so Autogenesis.Push can target this
/// device), and keep it fresh on rotation.
///
/// It NEVER raises the system prompt by itself. It used to, on every home
/// load, which spent the one-time iOS prompt on somebody with no event and no
/// reason to say yes (FRONT-DOOR, Sep 18 2026).
///
/// Safe to call unconditionally — if Firebase/messaging isn't available on the
/// platform (or web has no VAPID key), it logs and no-ops rather than throwing.
class PushService {
  PushService._();
  static final PushService instance = PushService._();

  // Web push requires a VAPID key (Firebase console → Cloud Messaging → Web
  // Push certificates). Leave empty until web push is set up; web is skipped
  // while it's blank.
  static const String _webVapidKey = String.fromEnvironment('FIREBASE_WEB_VAPID_KEY');

  bool _wired = false;

  /// Where permission stands, without asking.
  Future<PushAsk> status() async {
    // On the web Firebase starts here, the first time push matters
    // (FirebaseBoot) – never at boot.
    if (!await FirebaseBoot.ensure()) return PushAsk.unavailable;
    try {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      return _read(settings.authorizationStatus);
    } catch (e) {
      debugPrint('PushService.status failed (push disabled): $e');
      return PushAsk.unavailable;
    }
  }

  /// Register this device's token if the person has already allowed
  /// notifications. Never prompts. Idempotent.
  Future<void> registerIfAllowed(UserChannelService channel) async {
    if (await status() == PushAsk.allowed) await _registerToken(channel);
  }

  /// Raise the system prompt – call only after the person said yes on our own
  /// screen – and register the token when it is granted. Returns where the
  /// device ended up.
  Future<PushAsk> requestAndRegister(UserChannelService channel) async {
    if (!await FirebaseBoot.ensure()) return PushAsk.unavailable;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      final result = _read(settings.authorizationStatus);
      if (result == PushAsk.allowed) await _registerToken(channel);
      return result;
    } catch (e) {
      debugPrint('PushService.requestAndRegister failed (push disabled): $e');
      return PushAsk.unavailable;
    }
  }

  bool _tapsWired = false;
  StreamSubscription<RemoteMessage>? _tapSub;

  /// UX-AUDIT-2 H1 — A TAP GOES SOMEWHERE. The app never read a tap: every
  /// notification opened the home screen whatever it was about. `onTap` gets
  /// the push's data (`kind`, `build_id`, `delivery_id`, `invite_id`) for a
  /// tap that cold-started the app and for every tap while it runs in the
  /// background. Wired once; a later call replaces the handler (a new sign-in
  /// is a new home). Web taps are the service worker's and the event address
  /// (`fcm_options.link`).
  Future<void> listenForTaps(void Function(Map<String, String> data) onTap) async {
    if (kIsWeb) return;
    if (!await FirebaseBoot.ensure()) return;
    try {
      await _tapSub?.cancel();
      _tapSub = FirebaseMessaging.onMessageOpenedApp.listen((m) => onTap(_data(m)));
      if (!_tapsWired) {
        _tapsWired = true;
        final initial = await FirebaseMessaging.instance.getInitialMessage();
        if (initial != null) onTap(_data(initial));
      }
    } catch (e) {
      debugPrint('PushService.listenForTaps failed (push disabled): $e');
    }
  }

  Map<String, String> _data(RemoteMessage m) =>
      m.data.map((k, v) => MapEntry(k, v?.toString() ?? ''));

  PushAsk _read(AuthorizationStatus s) => switch (s) {
        AuthorizationStatus.authorized || AuthorizationStatus.provisional => PushAsk.allowed,
        AuthorizationStatus.denied => PushAsk.blocked,
        AuthorizationStatus.notDetermined => PushAsk.ask,
      };

  Future<void> _registerToken(UserChannelService channel) async {
    if (!await FirebaseBoot.ensure()) return;
    try {
      final messaging = FirebaseMessaging.instance;

      // Web with no VAPID key configured → can't get a token; skip cleanly.
      if (kIsWeb && _webVapidKey.isEmpty) {
        debugPrint('PushService: web VAPID key not set – skipping web push.');
        return;
      }

      final token = await messaging.getToken(
        vapidKey: kIsWeb ? _webVapidKey : null,
      );
      if (token != null && token.isNotEmpty) {
        await channel.registerPushToken(token, _platform());
      }

      // Wire the refresh listener once; re-register whenever the token rotates.
      if (!_wired) {
        _wired = true;
        messaging.onTokenRefresh.listen((t) {
          if (t.isNotEmpty) channel.registerPushToken(t, _platform());
        });
      }
    } catch (e) {
      debugPrint('PushService register failed (push disabled): $e');
    }
  }

  String _platform() {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform.name; // android | iOS | macOS | …
  }
}
