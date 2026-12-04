import 'package:flutter/foundation.dart';

class Config {
  /// One install can serve both clients from the same origin. Set an explicit
  /// Phoenix origin when deploying the API and Flutter separately.
  static const String _backendOrigin = String.fromEnvironment('MIMI_BACKEND_ORIGIN');
  static Uri get backend {
    if (_backendOrigin.isNotEmpty) return Uri.parse(_backendOrigin);
    if (kIsWeb && kReleaseMode) return Uri.parse(Uri.base.origin);
    return Uri.parse('http://localhost:4000');
  }

  static String get backendHost => backend.authority;
  static bool get useTls => backend.scheme == 'https';
  static String get httpScheme => backend.scheme;
  static String get wsScheme => useTls ? 'wss' : 'ws';
  static String get apiBase => backend.resolve('/api/v1').toString();
  static String get mcpUrl => backend.resolve('/mcp').toString();
  static String get socketUrl => backend.replace(scheme: wsScheme, path: '/socket/websocket').toString();

  static String get agentSocketUrl => backend.replace(scheme: wsScheme, path: '/agent-socket/websocket').toString();

  // Hosts whose /verify universal links this app will handle. An allowlist
  // (not a hard-coded equality) so staging/custom domains can be added without
  // silently dropping their links.
  static Set<String> get authLinkHosts => {
    backend.host,
    webApexDomain,
    if (!kReleaseMode) 'localhost',
  };

  // ---- Federated sign-in (Sign in with Google / Apple) ----
  //
  // OAuth CLIENT IDS, not secrets: they ship inside the app binary and the web
  // bundle by design, and the server independently verifies every token
  // against its own audience list. Supplied at build time so a build can be
  // pointed at a different project without a code change:
  //
  //   flutter build ... --dart-define=GOOGLE_CLIENT_ID=... \
  //                     --dart-define=GOOGLE_SERVER_CLIENT_ID=... \
  //                     --dart-define=APPLE_SERVICES_ID=...
  //
  // EMPTY IS THE SAFE DEFAULT. FederatedSignIn hides a provider's button when
  // its ids are blank, so an unconfigured build simply shows the existing
  // email options rather than a button that always fails.

  static const _googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
  static const _googleIosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  /// This platform's OWN client id. Web and iOS each identify themselves with
  /// a different one, so picking the wrong one produces a `bad_audience`
  /// rejection that looks like a server bug rather than a config error.
  /// Android is deliberately blank — it has no client id of its own in this
  /// flow, it names the web client via [googleServerClientId] instead.
  static String get googleClientId {
    if (kIsWeb) return _googleWebClientId;
    return defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS
        ? _googleIosClientId
        : '';
  }

  /// The WEB client id, always — the audience a native client asks Google to
  /// mint the ID token for, so one server-side audience covers every platform.
  static const String googleServerClientId = _googleWebClientId;

  /// Apple Services ID — the web/Android identifier, distinct from the iOS
  /// bundle id (native iOS uses the bundle id and needs nothing here).
  static const String appleServicesId = String.fromEnvironment('APPLE_SERVICES_ID');

  /// Return URL registered against the Services ID in the Apple portal.
  ///
  static String get appleRedirectUri => const bool.hasEnvironment('APPLE_REDIRECT_URI')
      ? const String.fromEnvironment('APPLE_REDIRECT_URI')
      : backend.resolve('/auth/apple/callback').toString();

  // ---- Validated client descriptor (attribution) ----
  // "Dart/3.12 (dart:io)" identifies every native platform at once, so the
  // client DECLARES what it is and the server validates against a closed
  // vocabulary. Distribution channel is build-time truth via --dart-define
  // (set in the build workflow), never runtime inference.
  static const String distChannel = String.fromEnvironment(
    'DIST_CHANNEL',
    defaultValue: kReleaseMode ? 'unknown' : 'dev',
  );
  static const String appVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: 'unknown');

  static String get platformName {
    if (kIsWeb) return 'web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return 'ios';
      case TargetPlatform.android:
        return 'android';
      case TargetPlatform.macOS:
        return 'macos';
      case TargetPlatform.windows:
        return 'windows';
      case TargetPlatform.linux:
        return 'linux';
      default:
        return 'unknown';
    }
  }

  // The public web-app apex — used to detect app slugs (<slug>.mimi.example).
  // In dev the app runs on localhost, so slug subdomains are a prod-only concept.
  static const _webOrigin = String.fromEnvironment('MIMI_WEB_ORIGIN');
  static Uri get webOrigin => _webOrigin.isNotEmpty
      ? Uri.parse(_webOrigin)
      : (kIsWeb && kReleaseMode ? Uri.parse(Uri.base.origin) : Uri.parse('http://localhost:3000'));
  static String get webApexDomain => webOrigin.host;

  // ADDRESS-PLAN: an event lives at <apex>/<handle>/<event>. A handle is a
  // username (3–30 of letters, numbers, underscore), and these first segments
  // are never one – the server reserves the same words
  // (Accounts.User @reserved_usernames), so a static page is never read as an
  // event address.
  static const Set<String> reservedHandles = {
    'admin', 'root', 'system', 'support', 'help', 'share', 'files', 'auth',
    'verify', 'maps', 'privacy', 'legal', 'icons', 'assets', 'api', 'dev',
    'agents', 'agent', 'oauth', 'mcp', 'fonts', 'exports', 'embed', 'socket',
    '__event_head', 'anthropic', 'claude', 'null', 'undefined',
    'webhooks', 'canvaskit', 'public', 'mimi', 'www', 'app', 'apps',
    'settings', 'login', 'logout', 'signup', 'events', 'event', 'invite',
  };

  /// `(handle, path)` when [segments] are an event address, else null.
  static (String, String)? eventAddress(List<String> segments) {
    final segs = segments.where((s) => s.isNotEmpty).toList();
    if (segs.length != 2) return null;
    final handle = segs[0];
    final path = segs[1].toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_]{3,30}$').hasMatch(handle)) return null;
    if (reservedHandles.contains(handle.toLowerCase())) return null;
    if (!RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$').hasMatch(path)) return null;
    return (handle.toLowerCase(), path);
  }

  // First-party subdomains that are NEVER app slugs.
  static const Set<String> reservedSubdomains = {
    'www', 'api', 'app', 'apps', 'admin', 'dashboard', 'mail', 'cdn',
    'static', 'assets', 'media', 'm', 'mobile', 'web', 'dev', 'staging',
  };

  // Cloudflare Image Transformations: route image delivery through
  // /cdn-cgi/image for automatic WebP/AVIF + resize (smaller, faster images) off
  // the S3 originals — no storage migration. OFF by default: turn it on ONLY
  // after enabling "Transformations" AND "resize images from any origin" in the
  // Cloudflare dashboard, otherwise the transform endpoint rejects the S3 source
  // and images break.
  static const bool optimizeImages = bool.fromEnvironment('MIMI_OPTIMIZE_IMAGES');
  static String get imageCdnHost => webApexDomain;

  /// Wrap a remote image URL in the Cloudflare transform endpoint. No-op when
  /// optimization is off, in debug, for non-http URLs (data:/blob:/asset), or a
  /// URL that's already transformed.
  static String cfImage(String url, {int? width}) {
    if (!optimizeImages || kDebugMode) return url;
    if (!url.startsWith('http')) return url;
    if (url.contains('/cdn-cgi/image/')) return url;
    final opts = <String>[
      'format=auto',
      'quality=85',
      if (width != null && width > 0) 'width=$width',
    ];
    return 'https://$imageCdnHost/cdn-cgi/image/${opts.join(',')}/$url';
  }

  // Map-tile proxy base (key injected server-side). Tile layer appends
  // /{style}/{z}/{x}/{y}.
  static String get tilesBase => '$httpScheme://$backendHost/maps/tiles';
}
