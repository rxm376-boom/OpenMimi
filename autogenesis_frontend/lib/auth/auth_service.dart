import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import '../config.dart';
import 'agent_browser_session.dart';
// OS version behind a conditional import: dart:io's Platform doesn't exist on
// web, so the stub reports 'unknown' there (same pattern as clear_url_*).
import 'os_version_stub.dart' if (dart.library.io) 'os_version_io.dart';
import '../services/device_model.dart';

class AuthResult {
  final String token;
  final int userId;
  final String email;

  AuthResult({required this.token, required this.userId, required this.email});
}

/// The server's receipt for a magic-link request. The attempt_id is what the
/// 6-digit code verifies against — and the funnel's correlation id.
class MagicLinkRequest {
  final String attemptId;
  MagicLinkRequest({required this.attemptId});
}

/// A persisted in-flight code attempt. iOS routinely kills the app while the
/// user switches to Mail — if the attempt only lives in memory, coming back
/// means the code screen is gone and the emailed code is orphaned. Persisting
/// {attempt_id, email, requested_at} lets a relaunch resume code entry for as
/// long as the code is honorable server-side.
class PendingAttempt {
  final String attemptId;
  final String email;
  final DateTime requestedAt;

  PendingAttempt({
    required this.attemptId,
    required this.email,
    required this.requestedAt,
  });
}

/// The server explicitly refused the session (revoked, expired, or signed with
/// a rotated secret) — as opposed to a network hiccup. Callers use this to
/// force a clean logout instead of spinning on a dead credential.
class SessionRevokedException implements Exception {
  @override
  String toString() => 'SessionRevokedException';
}

/// No handshake token this attempt — the server was unreachable, timed out,
/// or answered with something other than a token or a refusal. NOT a reason
/// to send the session token: the socket treats it as a failed attempt and
/// retries with a fresh fetch.
class SocketTokenUnavailableException implements Exception {
  SocketTokenUnavailableException(this.reason);
  final String reason;

  @override
  String toString() => 'SocketTokenUnavailableException: $reason';
}

class AuthService {
  static const _tokenKey = 'autogenesis_token';
  static const _userIdKey = 'autogenesis_user_id';
  static const _emailKey = 'autogenesis_email';
  static const _installIdKey = 'autogenesis_install_id';
  static const _pendingAttemptKey = 'autogenesis_pending_attempt';

  // How long a persisted attempt is worth restoring. Mirrors the server's
  // @attempt_validity_minutes — past this the code is dead anyway.
  static const _pendingAttemptTtl = Duration(minutes: 15);

  /// Per-launch correlation id: distinguishes "one user, three app sessions"
  /// from "three users" in the funnel without any fingerprinting. Minted once
  /// per process, memory-only by design (a new launch IS a new session).
  static final String clientSessionId = _randomHex(16);

  final _storage = const FlutterSecureStorage();
  String? _installId;

  static String _randomHex(int bytes) {
    final rng = Random.secure();
    return List.generate(
      bytes,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  // ---- Anonymous installation id -----------------------------------------
  // Client-minted once, persisted in secure storage, never rotated. This is
  // the safe attribution anchor (first launches, reinstalls, authed devices)
  // — no fingerprinting, no IPs.
  Future<String> installId() async {
    if (AgentBrowserSession.isolated) return clientSessionId;
    if (_installId != null) return _installId!;
    var id = await _storage.read(key: _installIdKey);
    if (id == null || id.isEmpty) {
      id = _randomHex(16);
      await _storage.write(key: _installIdKey, value: id);
    }
    _installId = id;
    return id;
  }

  /// Validated client descriptor — replaces "Dart/3.12 (dart:io)" guesswork.
  /// Sent as the X-Mimi-Client header on auth calls and as socket params.
  Future<Map<String, String>> clientDescriptor() async {
    return {
      'platform': Config.platformName,
      'app_version': Config.appVersion,
      'os_version': osVersion(), // 'unknown' on web
      'device_model': await deviceModel(), // 'iPhone15,3' / 'Pixel 8' / browser name
      'dist_channel': Config.distChannel,
      'install_id': await installId(),
      'client_session_id': clientSessionId,
    };
  }

  Future<Map<String, String>> _headers({bool bearer = false}) async {
    final h = {
      'content-type': 'application/json',
      'x-mimi-client': jsonEncode(await clientDescriptor()),
    };
    if (bearer) {
      // Attach the stored session when we have one. On the verify endpoints
      // this is the "I am confirming my OWN email" signal: the server keeps a
      // self-confirming registrant's password and sessions intact, while an
      // unauthenticated confirmation of a contested (password-squatted)
      // account revokes the squatter's credentials. Only the in-app paths can
      // send this — a link finished in a BROWSER always applies the defense
      // (deliberate; see verify_magic_link_web_submit). Optional by contract —
      // auth never depends on it.
      final token = AgentBrowserSession.isolated
          ? AgentBrowserSession.current?.token
          : await _storage.read(key: _tokenKey);
      if (token != null && token.isNotEmpty) h['authorization'] = 'Bearer $token';
    }
    return h;
  }

  // ---- Pending attempt persistence (survives app kill / relaunch) ---------

  Future<void> persistPendingAttempt(String attemptId, String email) async {
    if (AgentBrowserSession.isolated) return;
    await _storage.write(
      key: _pendingAttemptKey,
      value: jsonEncode({
        'attempt_id': attemptId,
        'email': email,
        'requested_at': DateTime.now().toUtc().toIso8601String(),
      }),
    );
  }

  /// The restorable in-flight attempt, or null (none, corrupt, or past TTL —
  /// stale/corrupt entries are cleared on read).
  Future<PendingAttempt?> loadPendingAttempt() async {
    if (AgentBrowserSession.isolated) return null;
    final String? raw;
    try {
      raw = await _storage.read(key: _pendingAttemptKey);
    } catch (_) {
      return null;
    }
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final attemptId = m['attempt_id'] as String?;
      final email = m['email'] as String?;
      final at = DateTime.tryParse((m['requested_at'] as String?) ?? '');
      if (attemptId == null || attemptId.isEmpty || email == null || at == null) {
        await clearPendingAttempt();
        return null;
      }
      if (DateTime.now().toUtc().difference(at) > _pendingAttemptTtl) {
        await clearPendingAttempt();
        return null;
      }
      return PendingAttempt(attemptId: attemptId, email: email, requestedAt: at);
    } catch (_) {
      await clearPendingAttempt();
      return null;
    }
  }

  Future<void> clearPendingAttempt() async {
    if (AgentBrowserSession.isolated) return;
    try {
      await _storage.delete(key: _pendingAttemptKey);
    } catch (_) {}
  }

  // ---- Magic link + 6-digit code ------------------------------------------

  /// Request a sign-in email (link + 6-digit code). Returns the attempt id the
  /// code screen verifies against.
  Future<MagicLinkRequest> sendMagicLink(String email) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/magic-link'),
      headers: await _headers(),
      body: jsonEncode({'email': email}),
    );

    if (response.statusCode != 200) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      throw Exception(body['error'] ?? 'Failed to send link (${response.statusCode})');
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return MagicLinkRequest(attemptId: (body['attempt_id'] ?? '') as String);
  }

  /// Complete sign-in with the emailed 6-digit code — the reliable path that
  /// works no matter where (or whether) the emailed link was opened.
  Future<AuthResult> verifyCode(String attemptId, String code) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/verify-code'),
      headers: await _headers(bearer: true),
      body: jsonEncode({'attempt_id': attemptId, 'code': code}),
    );

    if (response.statusCode == 200) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'That code isn\'t valid.');
  }

  /// ANOTHER ADDRESS ON THIS ACCOUNT (audit review, Sep 19 2026). The code
  /// goes to the address being added, because landing in that inbox is the
  /// proof. Neither of these two ever mints a session – the first returns an
  /// attempt id, the second the address that just joined the account.
  ///
  /// An invitation sent to any address you own can be opened by the account
  /// you actually use only once that address is on it.
  // ---- Connected services (CALLS-PLAN §3.1) ---------------------------------
  //
  // A SERVICE connection, never a login: `provider` is "zoom". Bearer-
  // authenticated; the server never hands a token back, only whether the
  // account is connected and to which service account.

  /// `{connected, account, configured}`, or null when it could not be read.
  Future<Map<String, dynamic>?> integrationStatus(String provider) async {
    try {
      final r = await http.get(
        Uri.parse('${Config.apiBase}/integrations/$provider/status'),
        headers: await _headers(bearer: true),
      );
      if (r.statusCode != 200) return null;
      final body = jsonDecode(r.body);
      return body is Map<String, dynamic> ? body : null;
    } catch (_) {
      return null;
    }
  }

  /// The service's own consent page to open, or an error in words.
  Future<({String? url, String? error})> integrationStart(String provider) async {
    try {
      final r = await http.post(
        Uri.parse('${Config.apiBase}/integrations/$provider/start'),
        headers: await _headers(bearer: true),
      );
      final body = jsonDecode(r.body);
      if (r.statusCode == 200 && body is Map && body['url'] is String) {
        return (url: body['url'] as String, error: null);
      }
      return (url: null, error: (body is Map ? body['error']?.toString() : null) ?? "Couldn't start connecting.");
    } catch (_) {
      return (url: null, error: "Couldn't reach Mimi. Try again.");
    }
  }

  Future<bool> integrationDisconnect(String provider) async {
    try {
      final r = await http.post(
        Uri.parse('${Config.apiBase}/integrations/$provider/disconnect'),
        headers: await _headers(bearer: true),
      );
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<String> startAddEmail(String email) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/add-email'),
      headers: await _headers(bearer: true),
      body: jsonEncode({'email': email}),
    );

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 200) return (body['attempt_id'] ?? '').toString();
    throw Exception(body['error'] ?? "Couldn't send that code.");
  }

  Future<String> confirmAddEmail(String attemptId, String code) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/add-email/verify'),
      headers: await _headers(bearer: true),
      body: jsonEncode({'attempt_id': attemptId, 'code': code}),
    );

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (response.statusCode == 200) return (body['email'] ?? '').toString();
    throw Exception(body['error'] ?? "That code isn't valid.");
  }

  /// Exchange the web-verify handoff code (60s, single-use, fragment-borne)
  /// for the real session. The long-lived token never rides a URL.
  Future<AuthResult> exchangeHandoffCode(String code) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/exchange'),
      headers: await _headers(),
      body: jsonEncode({'code': code}),
    );

    if (response.statusCode == 200) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'That sign-in expired – request a new link.');
  }

  /// Exchanges the short-lived email token for a session (native universal
  /// link path). POST — a scanner's GET never consumes the link.
  Future<AuthResult> verifyMagicLink(String token) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/verify'),
      headers: await _headers(bearer: true),
      body: jsonEncode({'token': token}),
    );

    if (response.statusCode == 200) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'This login link is invalid or has expired.');
  }

  // ---- Password flows ------------------------------------------------------

  /// Email + password login. Returns the same session token shape as the
  /// magic-link verify flow and persists it. Used by accounts that have a
  /// password set (e.g. the App Store / Play review account).
  Future<AuthResult> loginWithPassword(String email, String password) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/login'),
      headers: await _headers(),
      body: jsonEncode({'email': email, 'password': password}),
    );

    if (response.statusCode == 200) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'Incorrect email or password.');
  }

  /// Sign up with email + password. Creates a new account and returns/persists a
  /// session token, same shape as login. Throws if the email already exists.
  Future<AuthResult> registerWithPassword(String email, String password) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/register'),
      headers: await _headers(),
      body: jsonEncode({'email': email, 'password': password}),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'Could not create your account.');
  }

  /// Exchange a provider ID token for one of our sessions.
  ///
  /// Deliberately posts the token and nothing else. Email, name and verified
  /// status all live inside the signed token and are read by the SERVER after
  /// it checks the signature — sending them from here would be sending
  /// unverifiable claims. Sign-up is implicit: an unrecognised provider
  /// account creates a user (201) and the reply shape is identical either way,
  /// so this shares `_adoptResponse` with every other sign-in path.
  Future<AuthResult> signInWithProvider({
    required String provider,
    required String idToken,
    String? nonce,
  }) async {
    final response = await http.post(
      Uri.parse('${Config.apiBase}/auth/oauth'),
      headers: await _headers(),
      body: jsonEncode({
        'provider': provider,
        'id_token': idToken,
        if (nonce != null) 'nonce': nonce,
      }),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      return _adoptResponse(response.body);
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(body['error'] ?? 'That sign-in could not be completed.');
  }

  // ---- Session utilities ---------------------------------------------------

  /// Mint a 2-minute socket handshake token so the long-lived session token
  /// never appears in the websocket URL (URLs end up in access logs).
  ///
  /// Returns null ONLY for a server without the endpoint (404), where the
  /// session token is the one credential that can work. Throws
  /// [SessionRevokedException] on a refusal and [SocketTokenUnavailableException]
  /// on everything else, so a failed fetch never becomes a leaked token.
  Future<String?> fetchSocketToken(String apiToken) async {
    try {
      final response = await http
          .post(
            Uri.parse('${Config.apiBase}/auth/socket-token'),
            headers: {
              'content-type': 'application/json',
              'authorization': 'Bearer $apiToken',
            },
          )
          // 3s, not 5: this fetch is SERIAL time before the websocket
          // handshake. The session-token fallback is always available, so a
          // slow network should degrade to the fallback quickly rather than
          // eat most of the caller's connect budget.
          .timeout(const Duration(seconds: 3));

      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final t = body['socket_token'];
        if (t is String && t.isNotEmpty) return t;
        debugPrint('socket-token: 200 without a usable socket_token (${t.runtimeType})');
        throw SocketTokenUnavailableException('200 without a socket_token');
      }

      // A definitive refusal means the stored session is DEAD (revoked, aged
      // out, or signed with a rotated secret). Surfacing this — instead of
      // falling back to the dead token — is what turns "Socket connection
      // timed out" forever into a clean bounce back to sign-in.
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw SessionRevokedException();
      }

      // THE ONE CASE THE SESSION TOKEN IS STILL SENT: a server that predates
      // the endpoint. It can only authenticate the socket with the session
      // token, and nothing else would ever let this client connect to it.
      if (response.statusCode == 404) {
        debugPrint('socket-token: endpoint missing (404) – using the session token');
        return null;
      }

      debugPrint('socket-token: HTTP ${response.statusCode}');
      throw SocketTokenUnavailableException('HTTP ${response.statusCode}');
    } on SessionRevokedException {
      rethrow;
    } on SocketTokenUnavailableException {
      rethrow;
    } catch (e) {
      // Unreachable (a server restart, a dropped network) or timed out. This
      // used to fall back to the session token, which could never help — the
      // websocket goes to the same server this request just failed to reach —
      // and only put the long-lived token into the URL of every retry. The
      // caller treats this as a failed attempt instead, and the socket's
      // backoff fetches a fresh handshake token when the server answers.
      debugPrint('socket-token: fetch failed (${e.runtimeType}: $e)');
      throw SocketTokenUnavailableException(e.toString());
    }
  }

  /// Adopt a session token the backend already issued. No re-verification.
  Future<AuthResult> adoptSessionToken({
    required String token,
    required int userId,
    required String email,
  }) async {
    final result = AuthResult(token: token, userId: userId, email: email);
    await _persist(result);
    return result;
  }

  Future<AuthResult?> loadPersisted() async {
    if (AgentBrowserSession.isolated) return null;
    try {
      final token = await _storage.read(key: _tokenKey);
      final userId = int.tryParse(await _storage.read(key: _userIdKey) ?? '');
      final email = await _storage.read(key: _emailKey);
      if (token == null || userId == null || email == null) return null;
      return AuthResult(token: token, userId: userId, email: email);
    } catch (_) {
      // Keychain can be unavailable during launch. Leave the saved session
      // intact and let the app reach sign-in.
      debugPrint('Could not restore the saved session from secure storage.');
      return null;
    }
  }

  /// Logout: revoke the session SERVER-SIDE (best-effort), then clear locally.
  /// A captured old token is dead after this, not silently valid for 90 days.
  Future<void> logout() async {
    if (AgentBrowserSession.isolated) return;
    final token = await _storage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) {
      try {
        await http
            .post(
              Uri.parse('${Config.apiBase}/auth/logout'),
              headers: {
                'content-type': 'application/json',
                'authorization': 'Bearer $token',
              },
            )
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Offline logout still clears the device; the server row dies at its
        // 180-day ceiling. Never block logout on the network.
      }
    }
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _userIdKey);
    await _storage.delete(key: _emailKey);
  }

  Future<AuthResult> _adoptResponse(String responseBody) async {
    final body = jsonDecode(responseBody) as Map<String, dynamic>;
    final result = AuthResult(
      token: body['token'] as String,
      userId: body['user']['id'] as int,
      email: body['user']['email'] as String,
    );
    await _persist(result);
    return result;
  }

  Future<void> _persist(AuthResult result) async {
    if (AgentBrowserSession.isolated || result.token.startsWith('mab_')) {
      throw StateError('Companion sessions stay in their own tab.');
    }
    await _storage.write(key: _tokenKey, value: result.token);
    await _storage.write(key: _userIdKey, value: result.userId.toString());
    await _storage.write(key: _emailKey, value: result.email);
  }
}
